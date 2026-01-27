//
//  SafeVideoPlayer.swift
//  VideoPlayer
//
//  Created by Artem on 27.01.2026.
//

import SwiftUI
import AVKit
import Combine

/// Безопасный менеджер для AVPlayer, который автоматически обрабатывает готовность медиа и буферизацию
final class SafeVideoPlayerManager: NSObject, ObservableObject {
    
    // MARK: - Published Properties
    
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isReady: Bool = false
    @Published private(set) var currentTime: CMTime = .zero
    @Published private(set) var duration: CMTime = .zero
    
    // MARK: - Private Properties
    
    private var player: AVPlayer?
    private var playerItem: AVPlayerItem?
    
    private var statusObserver: NSKeyValueObservation?
    private var loadedTimeRangesObserver: NSKeyValueObservation?
    private var timeObserver: Any?
    private var didPlayToEndObserver: NSObjectProtocol?
    
    private var shouldPlayWhenReady: Bool = false
    private var shouldLoop: Bool = false
    private var minimumBufferDuration: TimeInterval = 1.0
    
    // MARK: - Initialization
    
    init(url: URL, shouldLoop: Bool = false, minimumBufferDuration: TimeInterval = 1.0) {
        self.shouldLoop = shouldLoop
        self.minimumBufferDuration = minimumBufferDuration
        super.init()
        setupPlayer(url: url)
    }
    
    deinit {
        cleanup()
    }
    
    // MARK: - Public Methods
    
    /// Безопасный метод play() - автоматически ждет готовности медиа и буферизации
    func play() {
        shouldPlayWhenReady = true
        
        guard let player = player, let item = playerItem else { return }
        
        if item.status == .readyToPlay {
            checkBufferAndPlay(player: player, item: item)
        }
    }
    
    func pause() {
        shouldPlayWhenReady = false
        player?.pause()
        isPlaying = false
    }
    
    func seek(to time: CMTime, completion: ((Bool) -> Void)? = nil) {
        if let completion {
            player?.seek(to: time, completionHandler: completion)
        } else {
            player?.seek(to: time)
        }
    }
    
    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }
    
    // MARK: - Private Methods
    
    private func setupPlayer(url: URL) {
        let asset = AVURLAsset(url: url)
        playerItem = AVPlayerItem(asset: asset)
        
        player = AVPlayer(playerItem: playerItem)
        player?.automaticallyWaitsToMinimizeStalling = true
        
        // Наблюдаем за статусом готовности
        statusObserver = playerItem?.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard let self = self, let player = self.player else { return }
            
            switch item.status {
            case .readyToPlay:
                self.isReady = true
                self.duration = item.duration
                
                if self.shouldPlayWhenReady {
                    self.checkBufferAndPlay(player: player, item: item)
                }
                
            case .failed:
                print("❌ Player item failed: \(item.error?.localizedDescription ?? "unknown error")")
                self.isReady = false
                
            case .unknown:
                self.isReady = false
                
            @unknown default:
                break
            }
        }
        
        // Наблюдаем за загрузкой буфера
        loadedTimeRangesObserver = playerItem?.observe(\.loadedTimeRanges, options: [.new]) { [weak self, weak player] item, _ in
            guard let self = self, let player = player else { return }
            
            // Проверяем буфер, если:
            // 1. Item готов к воспроизведению
            // 2. Мы хотим играть (shouldPlayWhenReady)
            // 3. Сейчас не играем (чтобы не спамить при уже идущем воспроизведении)
            if item.status == .readyToPlay && self.shouldPlayWhenReady && player.timeControlStatus != .playing {
                self.checkBufferAndPlay(player: player, item: item)
            }
        }
        
        // Наблюдаем за временем воспроизведения
        let interval = CMTime(seconds: 0.1, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserver = player?.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            self?.currentTime = time
        }
        
        // Наблюдаем за завершением воспроизведения (для зацикливания)
        if shouldLoop {
            didPlayToEndObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: playerItem,
                queue: .main
            ) { [weak self, weak player] _ in
                guard let self = self, let player = player else { return }
                
                // Устанавливаем флаг, что нужно играть после seek
                self.shouldPlayWhenReady = true
                
                // Перематываем на начало
                player.seek(to: .zero) { [weak self] finished in
                    guard let self = self else { return }
                    
                    if finished {
                        // После seek ждем готовности буфера перед стартом
                        // loadedTimeRangesObserver автоматически вызовет checkBufferAndPlay
                        // когда буфер будет готов
                        if let item = self.playerItem, item.status == .readyToPlay {
                            // Если уже готов, проверяем буфер сразу
                            self.checkBufferAndPlay(player: player, item: item)
                        }
                        // Если не готов, ждем через statusObserver или loadedTimeRangesObserver
                    }
                }
            }
        }
        
        // Наблюдаем за статусом воспроизведения
        player?.addObserver(self, forKeyPath: "timeControlStatus", options: [.new], context: nil)
    }
    
    private func checkBufferAndPlay(player: AVPlayer, item: AVPlayerItem) {
        guard shouldPlayWhenReady else { return }
        
        // Проверяем текущую позицию и буферизованные данные
        let currentTime = CMTimeGetSeconds(item.currentTime())
        let loadedTimeRanges = item.loadedTimeRanges
        
        if let timeRange = loadedTimeRanges.first?.timeRangeValue {
            let bufferedStart = CMTimeGetSeconds(timeRange.start)
            let bufferedEnd = CMTimeGetSeconds(timeRange.end)
            
            // Вычисляем доступный буфер от текущей позиции
            let availableBuffer = max(0, bufferedEnd - currentTime)
            
            if availableBuffer >= minimumBufferDuration {
                // Есть достаточно буфера - запускаем с небольшой задержкой
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    guard self.shouldPlayWhenReady else { return }
                    player.play()
                    self.isPlaying = true
                }
            } else {
                // Буфера недостаточно - ждем загрузки
                // loadedTimeRangesObserver автоматически вызовет этот метод снова
                // когда буфер будет готов
            }
        } else {
            // Нет информации о буфере - небольшая задержка и старт
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                guard self.shouldPlayWhenReady else { return }
                player.play()
                self.isPlaying = true
            }
        }
    }
    
    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey : Any]?, context: UnsafeMutableRawPointer?) {
        if keyPath == "timeControlStatus" {
            if let player = object as? AVPlayer {
                DispatchQueue.main.async {
                    switch player.timeControlStatus {
                    case .playing:
                        self.isPlaying = true
                    case .paused:
                        self.isPlaying = false
                    case .waitingToPlayAtSpecifiedRate:
                        self.isPlaying = false
                    @unknown default:
                        break
                    }
                }
            }
        } else {
            super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
        }
    }
    
    private func cleanup() {
        statusObserver?.invalidate()
        loadedTimeRangesObserver?.invalidate()
        
        if let timeObserver = timeObserver {
            player?.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        
        player?.removeObserver(self, forKeyPath: "timeControlStatus")
        
        if let observer = didPlayToEndObserver {
            NotificationCenter.default.removeObserver(observer)
            didPlayToEndObserver = nil
        }
        
        player?.pause()
        player = nil
        playerItem = nil
    }
    
    // MARK: - Internal Access
    
    var avPlayer: AVPlayer? {
        player
    }
}

// MARK: - SwiftUI View

/// Безопасная SwiftUI обертка для AVPlayer с простым API
struct SafeVideoPlayer: View {
    
    @StateObject private var manager: SafeVideoPlayerManager
    let showsPlaybackControls: Bool
    let videoGravity: AVLayerVideoGravity
    
    @Environment(\.scenePhase)
    private var scenePhase
    
    init(
        url: URL,
        shouldLoop: Bool = false,
        minimumBufferDuration: TimeInterval = 1.0,
        showsPlaybackControls: Bool = false,
        videoGravity: AVLayerVideoGravity = .resizeAspectFill
    ) {
        _manager = StateObject(wrappedValue: SafeVideoPlayerManager(
            url: url,
            shouldLoop: shouldLoop,
            minimumBufferDuration: minimumBufferDuration
        ))
        self.showsPlaybackControls = showsPlaybackControls
        self.videoGravity = videoGravity
    }
    
    var body: some View {
        VideoPlayerViewRepresentable(
            player: manager.avPlayer,
            showsPlaybackControls: showsPlaybackControls,
            videoGravity: videoGravity
        )
        .onAppear {
            manager.play()
        }
        .onDisappear {
            manager.pause()
        }
        .onChange(of: scenePhase) { oldValue, newValue in
            switch newValue {
            case .active:
                manager.play()
            case .background:
                break
            case .inactive:
                manager.pause()
            @unknown default:
                break
            }
        }
    }
}

// MARK: - ViewRepresentable

private struct VideoPlayerViewRepresentable: UIViewControllerRepresentable {
    
    let player: AVPlayer?
    let showsPlaybackControls: Bool
    let videoGravity: AVLayerVideoGravity
    
    func makeUIViewController(context: Context) -> VideoPlayerViewController {
        VideoPlayerViewController(
            player: player,
            showsPlaybackControls: showsPlaybackControls,
            videoGravity: videoGravity
        )
    }
    
    func updateUIViewController(_ uiViewController: VideoPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
        if uiViewController.showsPlaybackControls != showsPlaybackControls {
            uiViewController.showsPlaybackControls = showsPlaybackControls
        }
        if uiViewController.videoGravity != videoGravity {
            uiViewController.videoGravity = videoGravity
        }
    }
}

private final class VideoPlayerViewController: AVPlayerViewController {
    
    init(player: AVPlayer?, showsPlaybackControls: Bool, videoGravity: AVLayerVideoGravity) {
        super.init(nibName: nil, bundle: nil)
        self.player = player
        self.showsPlaybackControls = showsPlaybackControls
        self.videoGravity = videoGravity
        view.backgroundColor = .clear
        allowsVideoFrameAnalysis = false
        allowsPictureInPicturePlayback = false
    }
    
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
