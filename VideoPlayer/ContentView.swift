//
//  ContentView.swift
//  VideoPlayer
//
//  Created by Artem on 27.01.2026.
//

import SwiftUI
import AVKit

struct ContentView: View {
    
    let server: HLSCachingReverseProxyServer
    
    private var muxURL: URL {
        URL(string: "https://stream.mux.com/nfiAjq7Hdd21PcliV3k2s5pvm2vtsSgOwICC9Z7upNM.m3u8")!
    }
    
    var body: some View {
        ReelVideoView(
            url: server.reverseProxyURL(from: muxURL) ?? muxURL
//            url: muxURL
        )
    }
}

struct ReelVideoView: View {
    
    let url: URL
    
    var body: some View {
        SafeVideoPlayer(
            url: url,
            shouldLoop: true,  // Зацикливание включено
            minimumBufferDuration: 1.0,
            showsPlaybackControls: false,
            videoGravity: .resizeAspectFill
        )
        .ignoresSafeArea()
        .background(alignment: .top) {
            Text("Background")
                .foregroundStyle(Color.white)
        }
        .background(Color.gray)
        .overlay(alignment: .bottom) {
            VStack {
                Text("")
            }
        }
    }
}

