import Foundation

public enum AonsokuCoreBundle {
    public static var url: URL {
        guard let url = Bundle.module.url(forResource: "aonsoku-core.bundle", withExtension: "js") else {
            preconditionFailure("Missing packaged Aonsoku core bundle")
        }
        return url
    }
}
