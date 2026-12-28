import Foundation
import Network
import SwiftSignalKit

// TGHub Sync: the engine's requests to the owner's server, and nothing else: one address, no cookies, no cache, no
// redirects, no repetitions. The user's SOCKS5 proxy for Telegram carries them too; where that is not possible nothing
// is sent, since a direct connection would give away the address the proxy hides.
// (`Network` in this file is Apple's module, not TelegramCore's class.)

/// Why Sync does not connect while a proxy is on.
public enum TGHubSyncProxyProblem: Equatable {
    /// An MTProto or web proxy carries only Telegram.
    case mtproto
    /// SOCKS5 for these requests needs iOS 17.
    case system
}

enum TGHubSyncRoute: Equatable {
    /// The proxy settings have not been read yet.
    case unknown
    case direct
    case socks(host: String, port: Int32, username: String?, password: String?)
    case blocked(TGHubSyncProxyProblem)

    init(proxy: ProxyServerSettings?) {
        guard let proxy else {
            self = .direct
            return
        }
        switch proxy.connection {
        case let .socks5(username, password):
            if #available(iOS 17.0, macOS 14.0, *) {
                self = .socks(host: proxy.host, port: proxy.port, username: username, password: password)
            } else {
                self = .blocked(.system)
            }
        case .mtp, .web:
            self = .blocked(.mtproto)
        }
    }
}

/// Everything, the answers too, happens on `queue`.
final class TGHubSyncNetwork: NSObject, URLSessionDataDelegate {
    private static let maxResponse = 16 * 1024 * 1024

    private final class Request {
        let id: UInt64
        let task: URLSessionDataTask
        let completion: (Data?, TGHubSyncFault?) -> Void
        var data = Data()
        var timer: SwiftSignalKit.Timer?

        init(id: UInt64, task: URLSessionDataTask, completion: @escaping (Data?, TGHubSyncFault?) -> Void) {
            self.id = id
            self.task = task
            self.completion = completion
        }
    }

    private let queue: Queue
    private let delegateQueue: OperationQueue
    private var session: URLSession?
    /// By the number of the session's task.
    private var requests: [Int: Request] = [:]

    private(set) var route: TGHubSyncRoute = .unknown

    init(queue: Queue) {
        self.queue = queue
        self.delegateQueue = OperationQueue()
        self.delegateQueue.maxConcurrentOperationCount = 1
        self.delegateQueue.underlyingQueue = queue.queue
        super.init()
    }

    /// Ends what runs: a request must not finish on the way the user has just left.
    func setRoute(_ route: TGHubSyncRoute) {
        if self.route == route {
            return
        }
        self.route = route
        self.close()
    }

    func close() {
        let requests = self.requests
        self.requests = [:]
        self.session?.invalidateAndCancel()
        self.session = nil
        for request in requests.values {
            request.timer?.invalidate()
            // Neither the server nor the network is to blame.
            request.completion(nil, nil)
        }
    }

    private func currentSession() -> URLSession? {
        if let session = self.session {
            return session
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        switch self.route {
        case .unknown, .blocked:
            return nil
        case .direct:
            break
        case let .socks(host, port, username, password):
            guard #available(iOS 17.0, macOS 14.0, *), let portValue = UInt16(exactly: port), let endpointPort = NWEndpoint.Port(rawValue: portValue), !host.isEmpty else {
                return nil
            }
            var proxy = ProxyConfiguration(socksv5Proxy: .hostPort(host: NWEndpoint.Host(host), port: endpointPort))
            proxy.allowFailover = false
            if let username, !username.isEmpty {
                proxy.applyCredential(username: username, password: password ?? "")
            }
            configuration.proxyConfigurations = [proxy]
        }
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: self.delegateQueue)
        self.session = session
        return session
    }

    /// `completion` gets the body of the answer whatever its status, or nil; never at once, and not after `cancel`. With it
    /// goes what is wrong; nil: nothing, or nobody was asked.
    func send(id: UInt64, url: URL, body: Data, timeout: UInt32, completion: @escaping (Data?, TGHubSyncFault?) -> Void) {
        guard let session = self.currentSession() else {
            let fault: TGHubSyncFault? = self.route == .unknown ? nil : TGHubSyncFault(.other, TGHubSyncFault.Detail.proxy)
            self.queue.justDispatch {
                completion(nil, fault)
            }
            return
        }
        let interval = max(60.0, Double(timeout))
        var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: interval)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = body
        urlRequest.httpShouldHandleCookies = false
        urlRequest.setValue("application/cbor", forHTTPHeaderField: "Content-Type")
        // The system's own would name the application's build and the version of iOS.
        urlRequest.setValue("TGHub", forHTTPHeaderField: "User-Agent")
        let task = session.dataTask(with: urlRequest)
        let request = Request(id: id, task: task, completion: completion)
        let number = task.taskIdentifier
        self.requests[number] = request
        let timer = SwiftSignalKit.Timer(timeout: interval, repeat: false, completion: { [weak self] in
            self?.finish(number, data: nil, fault: TGHubSyncFault(.noAnswer, TGHubSyncFault.Detail.timeout))
        }, queue: self.queue)
        request.timer = timer
        timer.start()
        task.resume()
    }

    /// Without an answer.
    func cancel(id: UInt64) {
        for (number, request) in self.requests where request.id == id {
            request.timer?.invalidate()
            self.requests.removeValue(forKey: number)
            request.task.cancel()
        }
    }

    private func finish(_ number: Int, data: Data?, fault: TGHubSyncFault?) {
        guard let request = self.requests.removeValue(forKey: number) else {
            return
        }
        request.timer?.invalidate()
        if data == nil {
            request.task.cancel()
        }
        request.completion(data, fault)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard session === self.session, let request = self.requests[dataTask.taskIdentifier] else {
            return
        }
        if request.data.count + data.count > TGHubSyncNetwork.maxResponse {
            self.finish(dataTask.taskIdentifier, data: nil, fault: TGHubSyncFault(.noAnswer, TGHubSyncFault.Detail.notUnderstood))
            return
        }
        request.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard session === self.session, let request = self.requests[task.taskIdentifier] else {
            return
        }
        if let error {
            self.finish(task.taskIdentifier, data: nil, fault: self.fault(error as NSError))
        } else if let response = task.response {
            self.finish(task.taskIdentifier, data: request.data, fault: (response as? HTTPURLResponse).flatMap { TGHubSyncFault(status: $0.statusCode) })
        } else {
            self.finish(task.taskIdentifier, data: nil, fault: TGHubSyncFault(.noAnswer, TGHubSyncFault.Detail.notUnderstood))
        }
    }

    /// Only what kind of error it is: its texts would name the server.
    private func fault(_ error: NSError) -> TGHubSyncFault {
        guard error.domain == NSURLErrorDomain else {
            return TGHubSyncFault(.other)
        }
        // What the socket has said, 1 being the domain of errno.
        let isRefused = (error.userInfo["_kCFStreamErrorDomainKey"] as? Int) == 1 && (error.userInfo["_kCFStreamErrorCodeKey"] as? Int) == Int(ECONNREFUSED)
        var throughProxy = false
        if case .socks = self.route {
            throughProxy = true
        }
        return TGHubSyncFault(code: URLError.Code(rawValue: error.code), isRefused: isRefused, throughProxy: throughProxy)
    }
}
