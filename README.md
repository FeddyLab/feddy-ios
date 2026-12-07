<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/lockup-dark.svg">
    <img src=".github/lockup.svg" alt="Feddy" width="160">
  </picture>
</p>

# Feddy iOS SDK

In-app support for your users: submit feedback, get replies, done.
Swift Package, iOS 15+, zero third-party dependencies.

[Website](https://feddy.app) · [Documentation](https://feddy.app/docs) · [iOS quickstart](https://feddy.app/docs/quickstart/ios/swiftui) · [SDK reference](https://feddy.app/docs/reference/ios) · [Dashboard](https://dash.feddy.app)

## Installation

Add the package in Xcode (**File → Add Package Dependencies…**) or in
`Package.swift`:

```swift
.package(url: "https://github.com/FeddyLab/feddy-ios", from: "0.8.10")
```

## Quick start

Copy your project's ID from the [Feddy dashboard](https://dash.feddy.app)
(**Settings → Project ID**). New to Feddy? [Create a project](https://feddy.app/docs/getting-started/create-a-project) first.
It ships inside your binary, so it is public by design — checking it into
source control is fine.

Configure once at launch, then present the support UI from anywhere:

```swift
import Feddy

// SwiftUI
@main
struct MyApp: App {
    init() {
        Feddy.configure(projectId: "fd_...")
    }
    var body: some Scene { WindowGroup { ContentView() } }
}

// UIKit
func application(_ application: UIApplication,
                 didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    Feddy.configure(projectId: "fd_...")
    return true
}
```

```swift
Feddy.present()                    // home: greeting, new message, common questions, recent conversations
Feddy.presentNewConversation()     // straight into the compose form
```

Both calls work from UIKit and SwiftUI hosts — the UI is presented
modally over whatever is currently on screen.

## Local help & in-app actions (optional)

Register offline help entries (for example bundled video guides) and handle
action buttons triggered from local articles, cloud FAQ items, or automated
chat replies:

```swift
Feddy.localArticles = [
    FeddyLocalArticle(
        id: "getting-started",
        title: "Getting started guide",
        subtitle: "30s walkthrough",
        actionKey: "open_walkthrough"
    ),
]
Feddy.supportedActionKeys = ["open_walkthrough", "restore_purchase"]
Feddy.onAction = { key in
    switch key {
    case "open_walkthrough":
        // Present your local video or screen
        break
    case "restore_purchase":
        // Trigger purchase restoration
        break
    default:
        break
    }
}
```

Cloud FAQ entries and chat replies hide action buttons whose key is not in
`supportedActionKeys`, so older app versions never show dead buttons.

## Identify your user (optional)

```swift
Feddy.identify(
    userId: "u_123",
    email: "user@example.com",
    attributes: [
        "plan": "pro",
        "is_member": true,
        "trial_ends_at": Date(),
        "credits_left": 42,
    ]
)
```

Attribute values may be `String`, `Bool`, numbers, or `Date`; anything
else is dropped. Anonymous users work fine without `identify` — their
identity is a generated id stored in the Keychain, so history survives
reinstalls. More in [Identify users](https://feddy.app/docs/guides/identify-users).

## Unread badge

In SwiftUI, mark the row with the system's own badge — the one it puts
on rows in Settings — and the SDK keeps it current:

```swift
Form {
    Button(action: { Feddy.present() }) { Text("Support") }
        .feddyUnreadBadge()
}
```

A badge is placed at the very end of the row, so the row must not draw a
trailing chevron of its own — the badge would land outside it and read
backwards. Leave the trailing edge to the system (a plain row, or a
`NavigationLink`, which the system badges in front of the chevron).

`List`, `Form`, and `TabView` render badges. For a row that draws its own
chevron — or anywhere a red marker suits better than grey text — use the
marker instead, which you can put wherever the row wants it:

```swift
HStack {
    Text("Support")
    Spacer()
    FeddyUnreadDot()                    // or FeddyUnreadDot(showsCount: true)
    Image(systemName: "chevron.forward")
}
```

Both stay current on their own. To place the count somewhere neither
fits, observe it:

```swift
@ObservedObject private var unread = FeddyUnread.shared
```

From UIKit, or to drive something outside a view hierarchy:

```swift
Feddy.unreadCount { count in badge.isHidden = count == 0 }
Feddy.onUnreadCountChanged = { count in badge.isHidden = count == 0 }
```

Call `Feddy.refresh()` when your app enters the foreground. See the
[unread badge guide](https://feddy.app/docs/guides/unread-badge) for more
placements.

## Reply notifications

The SDK does not use remote push, so there is no APNs key to configure.
**The SDK posts no notifications and asks for no notification
permission.** A reply reaches the user two ways:

- **In the app** — when the user comes back with a reply they have not
  seen, a card slides in at the top of the screen; tapping it opens the
  conversation. Each reply shows at most once, and only replies from the
  last 14 days. It is drawn by the SDK over your screen, not posted as a
  notification. Set `Feddy.replyPopupsEnabled = false` around screens that
  must not be interrupted (a paywall, a game level) and back to `true`
  afterwards. `unreadCount`, `onUnreadCountChanged`, and the
  `FeddyUnreadDot` / `.feddyUnreadBadge()` views mark your entry point as
  well, refreshed by a foreground poll and by `refresh()`.
- **Away from the app** — if the user left an email address, the reply is
  emailed to them in full. The panel asks for one after the first message
  is sent, and again when a teammate replies. Someone who skips is not
  asked again; the envelope button in the panel's toolbar stays as the way
  back for as long as no address is on file. Replies are only ever emailed
  from a domain you verified in the dashboard (Settings → Email domain);
  until one is verified the panel does not ask for an address at all, and
  replies reach the user in the app only.

Local notifications were tried and removed in 0.3.0: they can only be
posted while the app is in the foreground, and iOS does not present a
foreground notification unless the host app implements
`UNUserNotificationCenterDelegate`. Claiming the delegate would take it
away from your app, and the one case worth notifying about — a reply
arriving while the app is closed — is unreachable either way.

## Auto-replies

If auto-reply is switched on in the dashboard, a matching answer appears in
the thread under the bot's name the moment the user sends a message, and
keeps doing so until someone on the team replies. The panel asks "Was this
helpful?" under the latest auto-reply. Yes closes the conversation as
resolved by the user — they can still reply within 7 days to reopen it. No
leaves it open and flags the reply in the dashboard. The question goes away
once answered or once a person has replied. Nothing to configure on the app
side: the strings ship in every language the SDK speaks.

## Images

Users can attach up to five images to a message, picked with the system
photo picker — no photo library permission prompt, because the picker runs
out of process and hands over only what was chosen. There is nothing to add
to your `Info.plist`. Each image is capped at 3000px on its long edge and
re-encoded as JPEG before it is uploaded, so a full-resolution photo does
not cost your user their data plan while a screenshot still arrives at the
size it was taken and stays readable.

Images sent from the dashboard appear the same way in the thread. Tapping
one opens it full screen.

The picker is iOS 16 and later. On iOS 15 the panel works as it always has,
without the image row.

## Localization

The panel follows the device language and ships in seventeen: English,
简体中文, 繁體中文, 日本語, 한국어, Deutsch, Français, Español, Português
(Brasil), Русский, Italiano, Türkçe, Polski, Bahasa Indonesia, Tiếng Việt,
ไทย and العربية. Anything else falls back to English. Your app does not
need to be localized into these languages itself: the panel picks its
language from the device, not from your app's localizations. In Arabic
the panel and the reply popup lay out right to left; the rest of your app
is untouched.

The five topics every project starts with — Bug, Feature, Question,
Billing, Other — are translated by the SDK. Topics you add in the
dashboard, the reply-time promise and auto-reply answers are translated
server-side: the SDK sends the device language as `X-Feddy-Locale`, and
whatever you filled in under Translations in the dashboard comes back in
that language, falling back to the default text otherwise.

## Privacy

The package ships a `PrivacyInfo.xcprivacy` declaring only what the SDK
needs to function: the user's email (optional), a user identifier, the
feedback content itself, and any images the user chooses to attach.
Nothing is used for tracking and there are no analytics.

## Example app

Open `Example/FeddyExample.xcodeproj`, paste a project ID into
`FeddyExampleApp.swift`, and run.

## Documentation

Full guides and the API reference live at [feddy.app/docs](https://feddy.app/docs).
For websites there is a [JavaScript SDK](https://feddy.app/docs/quickstart/web/javascript).

## License

MIT
