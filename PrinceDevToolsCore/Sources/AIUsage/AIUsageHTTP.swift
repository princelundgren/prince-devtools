import Foundation

/// Abstraction over HTTP requests so provider fetchers are unit-tested without live network calls.
public protocol AIUsageHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public enum AIUsageHTTPError: Error, Equatable, Sendable {
    case nonHTTPResponse
    case networkFailure(String)
}

/// Ephemeral HTTP client that disables disk/memory caches, disables cookies, and refuses
/// all redirects so bearer and CSRF tokens are never forwarded to another endpoint.
public final class AIUsageHTTPClient: AIUsageHTTPTransport, @unchecked Sendable {
    private let session: URLSession
    private let delegate: SessionDelegate

    public init(trustLoopbackSelfSigned: Bool = false) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        let delegate = SessionDelegate(trustLoopbackSelfSigned: trustLoopbackSelfSigned)
        self.delegate = delegate
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let urlError = error as? URLError, urlError.code == .cancelled {
                throw CancellationError()
            }
            throw AIUsageHTTPError.networkFailure(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw AIUsageHTTPError.nonHTTPResponse
        }
        return (data, http)
    }

    private final class SessionDelegate: NSObject, URLSessionTaskDelegate, URLSessionDelegate, @unchecked Sendable {
        let trustLoopbackSelfSigned: Bool

        init(trustLoopbackSelfSigned: Bool) {
            self.trustLoopbackSelfSigned = trustLoopbackSelfSigned
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            // None of the provider quota endpoints require redirects; refuse all to protect bearer/CSRF tokens.
            completionHandler(nil)
        }

        func urlSession(
            _ session: URLSession,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            let host = challenge.protectionSpace.host.lowercased()
            guard trustLoopbackSelfSigned,
                  challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  host == "127.0.0.1" || host == "::1" || host == "[::1]",
                  let trust = challenge.protectionSpace.serverTrust
            else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
    }
}
