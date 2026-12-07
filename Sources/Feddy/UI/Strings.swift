import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

/// The language the panel speaks: the device's, picked from the package's
/// own localizations. Not `Bundle.module` as is — that follows the host
/// app's localizations, so an English-only app showed English to a Chinese
/// phone while the server, reading the same `Locale.preferredLanguages`,
/// sent its topics in Chinese. Resolved once: iOS restarts apps when the
/// language changes.
enum FeddyLanguage {
    static let localization: String = Bundle.preferredLocalizations(
        from: Bundle.module.localizations,
        forPreferences: Locale.preferredLanguages
    ).first ?? "en"

    static let bundle: Bundle = Bundle.module
        .path(forResource: localization, ofType: "lproj")
        .flatMap(Bundle.init(path:)) ?? .module

    /// For dates and numbers, so "2 min ago" is in the panel's language too.
    static let locale = Locale(identifier: localization)

    static let isRightToLeft: Bool = {
        if #available(iOS 16, macOS 13, *) {
            return Locale.Language(identifier: localization).characterDirection == .rightToLeft
        }
        return Locale.characterDirection(forLanguage: localization) == .rightToLeft
    }()
}

/// UI copy in `FeddyLanguage`.
enum Strings {
    static var messages: String { localized("messages") }
    static var newMessage: String { localized("new_message") }
    static var send: String { localized("send") }
    static var composePlaceholder: String { localized("compose_placeholder") }
    static var replyPlaceholder: String { localized("reply_placeholder") }
    static var categoryHint: String { localized("topic") }
    static var categoryChoose: String { localized("topic_choose") }
    static var homeGreeting: String { localized("home_greeting") }
    static var sendUsAMessage: String { localized("send_us_message") }
    static var yourMessages: String { localized("your_messages") }
    static var commonQuestions: String { localized("common_questions") }
    static var helpCenter: String { localized("help_center") }
    static var searchHelp: String { localized("search_help") }
    static var noHelpMatches: String { localized("no_help_matches") }
    static var watchVideo: String { localized("watch_video") }
    static var openInBrowser: String { localized("open_in_browser") }
    static var stillNeedHelp: String { localized("still_need_help") }
    static var seeAll: String { localized("see_all") }
    static var you: String { localized("you") }
    static var submittedFallback: String { localized("submitted_fallback") }
    static var emailPromptTitle: String { localized("email_prompt_title") }
    static var emailPlaceholder: String { localized("email_placeholder") }
    static var emailSave: String { localized("email_save") }
    static var emailSkip: String { localized("email_skip") }
    static var emailAdd: String { localized("email_add") }
    static var emailInvalid: String { localized("email_invalid") }
    static var closedNotice: String { localized("closed_notice") }
    static var automatedNotice: String { localized("automated_notice") }
    static var talkToHuman: String { localized("talk_to_human") }
    static var handedOffNotice: String { localized("handed_off_notice") }
    static var retry: String { localized("retry") }
    static var sendFailed: String { localized("send_failed") }
    static var statusClosed: String { localized("status_closed") }
    static var newReply: String { localized("new_reply") }
    /// "%@ replied": the popup's title, %@ being who replied.
    static var repliedFormat: String { localized("replied_format") }
    static var errorGeneric: String { localized("error_generic") }
    static var rateLimited: String { localized("rate_limited") }
    static var attach: String { localized("attach") }
    static var attachTypeError: String { localized("attach_type_error") }
    static var attachSizeError: String { localized("attach_size_error") }
    static var attachCountError: String { localized("attach_count_error") }
    static var close: String { localized("close") }
    static var cancel: String { localized("cancel") }
    static var done: String { localized("done") }

    /// The topics every project is seeded with. Their labels live in
    /// the project row as English text, which cannot follow the user's
    /// language, so the SDK supplies its own translation for the seeded
    /// codes. Topics the developer added keep the label they typed.
    static func builtInCategoryLabel(_ code: String) -> String? {
        switch code {
        case "bug", "feature", "question", "billing", "other":
            return localized("category.\(code)")
        default:
            return nil
        }
    }

    private static func localized(_ key: String) -> String {
        NSLocalizedString(key, bundle: FeddyLanguage.bundle, comment: "")
    }
}

#if canImport(SwiftUI)
extension View {
    /// The panel's language and reading direction, set at every root the
    /// panel presents (a sheet does not reliably inherit them before iOS 17).
    /// Only the panel: the host app keeps its own.
    func feddyLanguage() -> some View {
        environment(\.locale, FeddyLanguage.locale)
            .environment(\.layoutDirection, FeddyLanguage.isRightToLeft ? .rightToLeft : .leftToRight)
    }
}

extension String {
    /// The direction this text runs in, from its first letter — what
    /// dir="auto" does on the web. A message someone wrote keeps its own
    /// direction inside a panel laid out the other way, so a wrapped English
    /// line in the Arabic panel does not hang off the right edge.
    var writingDirection: LayoutDirection {
        for scalar in unicodeScalars {
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF:
                return .rightToLeft
            default:
                if scalar.properties.isAlphabetic { return .leftToRight }
            }
        }
        return FeddyLanguage.isRightToLeft ? .rightToLeft : .leftToRight
    }
}
#endif
