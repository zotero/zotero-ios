//
//  ReadAloudAudioRequest.swift
//  Zotero
//
//  Created by Michal Rentka on 15.01.2026.
//  Copyright © 2026 Corporation for Digital Scholarship. All rights reserved.
//

/// Requests audio for given text. The server responds with a redirect to the audio file, which isn't followed, so that its URL is known before
/// the file is downloaded with `ReadAloudAudioFileRequest`.
struct ReadAloudAudioRequest: ApiRequest {
    let voiceId: String
    let text: String

    var endpoint: ApiEndpoint {
        return .zotero(path: "tts/speak")
    }

    var httpMethod: ApiHttpMethod {
        return .post
    }

    var encoding: ApiParameterEncoding {
        return .json
    }

    var parameters: [String: Any]? {
        return ["text": text, "voice": voiceId]
    }

    var headers: [String: String]? {
        return nil
    }

    var acceptableStatusCodes: Set<Int> {
        return DefaultStatusCodes.acceptable.union(DefaultStatusCodes.redirect)
    }

    var followsRedirects: Bool {
        return false
    }
}

/// Requests an audio file which `ReadAloudAudioRequest` redirects to.
struct ReadAloudAudioFileRequest: ApiRequest {
    let url: URL

    var endpoint: ApiEndpoint {
        return .other(url)
    }

    var httpMethod: ApiHttpMethod {
        return .get
    }

    var encoding: ApiParameterEncoding {
        return .url
    }

    var parameters: [String: Any]? {
        return nil
    }

    var headers: [String: String]? {
        return nil
    }
}

struct ReadAloudSampleRequest: ApiRequest {
    let voiceId: String

    var endpoint: ApiEndpoint {
        return .zotero(path: "tts/sample")
    }

    var httpMethod: ApiHttpMethod {
        return .get
    }

    var encoding: ApiParameterEncoding {
        return .url
    }

    var parameters: [String: Any]? {
        return ["voice": voiceId]
    }

    var headers: [String: String]? {
        return nil
    }
}
