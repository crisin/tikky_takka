import 'invite_url_native.dart'
    if (dart.library.js_interop) 'invite_url_web.dart'
    as platform;

/// The invitation the app was opened with: the part behind the `#` of the
/// page's address when it carries one, removed from the address so that it
/// does not stay in the history. `null` everywhere but in the browser.
///
/// Call before `runApp`: Flutter reads the address for its own routing.
String? takeInviteFromUrl() => platform.takeInviteFromUrl();
