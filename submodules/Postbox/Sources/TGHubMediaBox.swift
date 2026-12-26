import Foundation
import SwiftSignalKit

// TGHub: the deleted message history finishes a download that was running when its message was deleted.

public extension MediaBox {
    /// Whether the whole of this resource is here or is being downloaded now. Parts a player reads or a preview of a
    /// video do not count. Answers once.
    func tghubIsFetchedInFull(_ resource: MediaResource) -> Signal<Bool, NoError> {
        return Signal { subscriber in
            self.dataQueue.async {
                let context = self.fileContexts[resource.id] as? MediaBoxFileContextV2Impl
                subscriber.putNext(self.completedResourcePath(resource) != nil || (context?.tghubHasFullRangeRequest ?? false))
                subscriber.putCompletion()
            }
            return EmptyDisposable
        }
    }
}
