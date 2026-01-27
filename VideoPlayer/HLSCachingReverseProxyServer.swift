//
//  HLSCachingReverseProxyServer.swift
//  VideoPlayer
//
//  Created by Artem on 27.01.2026.
//

import CryptoKit
import PINCache
import ReadiumGCDWebServer

func sha256Hex(_ s: String) -> String {
    let digest = SHA256.hash(data: Data(s.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
}

open class HLSCachingReverseProxyServer {
    static let originURLKey = "__hls_origin_url"
    
    private let webServer: ReadiumGCDWebServer
    private let urlSession: URLSession
    private let cache: PINCaching
    
    private(set) var port: Int?
    
    public init(webServer: ReadiumGCDWebServer, urlSession: URLSession, cache: PINCaching) {
        self.webServer = webServer
        self.urlSession = urlSession
        self.cache = cache
        
        addRequestHandlers()
    }
    
    // MARK: Starting and Stopping Server
    
    open func start(port: UInt) {
        guard !webServer.isRunning else { return }
        self.port = Int(port)
        webServer.start(withPort: port, bonjourName: nil)
    }
    
    open func stop() {
        guard webServer.isRunning else { return }
        port = nil
        webServer.stop()
    }
    
    // MARK: Resource URL
    
    open func reverseProxyURL(from originURL: URL) -> URL? {
        guard let port else { return nil }
        
        guard var components = URLComponents(url: originURL, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = port
        
        let originURLQueryItem = URLQueryItem(name: Self.originURLKey, value: originURL.absoluteString)
        components.queryItems = (components.queryItems ?? []) + [originURLQueryItem]
        
        return components.url
    }
    
    // MARK: Request Handler
    
    private func addRequestHandlers() {
        addPlaylistHandler()
        addSegmentHandler()
    }
    
    private func addPlaylistHandler() {
        webServer
            .addHandler(
                forMethod: "GET",
                pathRegex: "^/.*\\.m3u8$",
                request: ReadiumGCDWebServerRequest.self
            ) { [weak self] request, completion in
                guard let self else {
                    return completion(ReadiumGCDWebServerDataResponse(statusCode: 500))
                }
            
                guard let originURL = originURL(from: request) else {
                    return completion(ReadiumGCDWebServerErrorResponse(statusCode: 400))
                }
            
                if let cachedData = cachedData(for: originURL) {
                    print("PLAYLIST GOT FROM CACHE \(originURL)")
                    return completion(ReadiumGCDWebServerDataResponse(
                        data: cachedData,
                        contentType: "application/x-mpegurl"
                    ))
                }
            
                print("PLAYLIST -> \(originURL.absoluteString)")
                let task = urlSession.dataTask(with: originURL) { data, response, _ in
                    guard let data, let response else {
                        return completion(ReadiumGCDWebServerErrorResponse(statusCode: 500))
                    }
                
                    let playlistData = self.reverseProxyPlaylist(with: data, forOriginURL: originURL)
                    let contentType = response.mimeType ?? "application/x-mpegurl"
                    print("PLAYLIST <- \(originURL.absoluteString)")
                    print(String(data: playlistData, encoding: .utf8)!)
                    completion(ReadiumGCDWebServerDataResponse(data: playlistData, contentType: contentType))
                    self.saveCacheData(playlistData, for: originURL)
                }
            
                task.resume()
            }
    }
    
    private func addSegmentHandler() {
//        webServer.addHandler(forMethod: <#T##String#>, pathRegex: <#T##String#>, request: <#T##AnyClass#>) { <#ReadiumGCDWebServerRequest#>, <#@escaping ReadiumGCDWebServerCompletionBlock#> in
//            <#code#>
//        }
        
        webServer.addHandler(
            forMethod: "GET",
            pathRegex: #"^/.*\.(ts|m4s|mp4)$"#,
            request: ReadiumGCDWebServerRequest.self
        ) { [weak self] request, completion in
            guard let self else {
                return completion(ReadiumGCDWebServerDataResponse(statusCode: 500))
            }
            
            guard let originURL = originURL(from: request) else {
                return completion(ReadiumGCDWebServerErrorResponse(statusCode: 400))
            }
            
            if let cachedData = cachedData(for: originURL) {
                print("SEGMENT GOT FROM CACHE \(originURL)")
                return completion(ReadiumGCDWebServerDataResponse(data: cachedData, contentType: "video/mp2t"))
            }
            
            print("SEGMENT -> \(originURL.absoluteString)")
            let task = urlSession.dataTask(with: originURL) { data, response, _ in
                guard let data, let response else {
                    return completion(ReadiumGCDWebServerErrorResponse(statusCode: 500))
                }
                
                let contentType = response.mimeType ?? self.defaultContentType(for: originURL)
                completion(ReadiumGCDWebServerDataResponse(data: data, contentType: contentType))
                
                print("SEGMENT <- \(originURL.absoluteString)")
                self.saveCacheData(data, for: originURL)
            }
            
            task.resume()
        }
    }
    
    private func defaultContentType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "ts": return "video/mp2t"
        case "m4s": return "video/iso.segment" // или "video/mp4" (часто ок)
        case "mp4": return "video/mp4"
        default: return "application/octet-stream"
        }
    }
    
    private func originURL(from request: ReadiumGCDWebServerRequest) -> URL? {
        guard let encodedURLString = request.query?[Self.originURLKey] else { return nil }
        guard let urlString = encodedURLString.removingPercentEncoding else { return nil }
        let url = URL(string: urlString)
        return url
    }
    
    // MARK: Manipulating Playlist
    
    private func reverseProxyPlaylist(with data: Data, forOriginURL originURL: URL) -> Data {
        String(data: data, encoding: .utf8)!
            .components(separatedBy: .newlines)
            .map { line in self.processPlaylistLine(line, forOriginURL: originURL) }
            .joined(separator: "\n")
            .data(using: .utf8)!
    }
    
    private func processPlaylistLine(_ line: String, forOriginURL originURL: URL) -> String {
        guard !line.isEmpty else { return line }
        
        if line.hasPrefix("#") {
            return lineByReplacingURI(line: line, forOriginURL: originURL)
        }
        
        if let originalSegmentURL = absoluteURL(from: line, forOriginURL: originURL),
           let reverseProxyURL = reverseProxyURL(from: originalSegmentURL) {
            return reverseProxyURL.absoluteString
        }
        
        return line
    }
    
    private func lineByReplacingURI(line: String, forOriginURL originURL: URL) -> String {
        let uriPattern = try! NSRegularExpression(pattern: "URI=\"(.*)\"")
        let lineRange = NSMakeRange(0, line.count)
        guard let result = uriPattern.firstMatch(in: line, options: [], range: lineRange) else { return line }
        
        let uri = (line as NSString).substring(with: result.range(at: 1))
        guard let absoluteURL = absoluteURL(from: uri, forOriginURL: originURL) else { return line }
        guard let reverseProxyURL = reverseProxyURL(from: absoluteURL) else { return line }
        
        return uriPattern.stringByReplacingMatches(
            in: line,
            options: [],
            range: lineRange,
            withTemplate: "URI=\"\(reverseProxyURL.absoluteString)\""
        )
    }
    
    private func absoluteURL(from line: String, forOriginURL originURL: URL) -> URL? {
//        guard ["m3u8", "ts"].contains(originURL.pathExtension) else { return nil }
//
//        if line.hasPrefix("http://") || line.hasPrefix("https://") {
//            return URL(string: line)
//        }
//
//        guard let scheme = originURL.scheme, let host = originURL.host else { return nil }
//
//        let path: String
//        if line.hasPrefix("/") {
//            path = line
//        } else {
//            path = originURL.deletingLastPathComponent().appendingPathComponent(line).path
//        }
//
//        return URL(string: scheme + "://" + host + path)?.standardized
        
        // достаточно того, что originURL вообще валидный URL, не надо ограничивать расширение
        if line.hasPrefix("http://") || line.hasPrefix("https://") {
            return URL(string: line)
        }

        guard let scheme = originURL.scheme, let host = originURL.host else { return nil }

        let path: String
        if line.hasPrefix("/") {
            path = line
        } else {
            path = originURL.deletingLastPathComponent().appendingPathComponent(line).path
        }
        return URL(string: scheme + "://" + host + path)?.standardized
    }
    
    // MARK: Caching
    
    private func cachedData(for resourceURL: URL) -> Data? {
        let key = cacheKey(for: resourceURL)
        return cache.object(forKey: key) as? Data
    }
    
    private func saveCacheData(_ data: Data, for resourceURL: URL) {
        let key = cacheKey(for: resourceURL)
        print("SEGMENT SAVED BY KEY \(key)")
        cache.setObject(data, forKey: key)
    }
    
    private func cacheKey(for resourceURL: URL) -> String {
        guard var components = URLComponents(url: resourceURL, resolvingAgainstBaseURL: false) else {
            return resourceURL.absoluteString
        }

        var items = components.queryItems ?? []
        items.removeAll { ["signature", "token", "expires"].contains($0.name) }
        items.sort { $0.name < $1.name }

        components.queryItems = items
        components.fragment = nil

        return sha256Hex((components.url ?? resourceURL).absoluteString)
    }
}

// swiftlint:enable all
