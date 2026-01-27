//
//  VideoPlayerApp.swift
//  VideoPlayer
//
//  Created by Artem on 27.01.2026.
//

import SwiftUI
import PINCache
import ReadiumGCDWebServer

@main
struct VideoPlayerApp: App {
    
    private let server: HLSCachingReverseProxyServer
    
    init() {
        server = HLSCachingReverseProxyServer(
            webServer: ReadiumGCDWebServer(),
            urlSession: URLSession(configuration: .default),
            cache: PINCache.shared
        )
        
        server.start(port: 1234)
    }
    
    var body: some Scene {
        WindowGroup {
            ContentView(server: server)
        }
    }
}
