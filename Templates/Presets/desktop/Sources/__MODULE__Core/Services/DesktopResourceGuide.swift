import Foundation

public enum DesktopResourceGuide {
    public static var bundleName: String {
        let packageName = "__MODULE__"
        let targetName = "__MODULE__Core"
        return "\(packageName)_\(targetName)"
    }

    public static func loadSampleText(mainBundle: Bundle = .main) -> String? {
        guard let url = AppResourceBundle.url(
            forResource: "SampleGuide",
            withExtension: "txt",
            inBundleNamed: bundleName,
            mainBundle: mainBundle,
            fallback: { Bundle.module }
        ) else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}
