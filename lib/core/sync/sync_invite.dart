/// An invitation to a shared set as a link:
///
/// ```
/// https://<web app>/#join=<set id>.<secret>.<server>
/// ```
///
/// Everything sits behind the `#`, which a browser does not send to the
/// server it loads the page from.
final class SyncInvite {
  const SyncInvite({
    required this.setId,
    required this.secret,
    required this.serverUrl,
  });

  static const _marker = 'join=';

  final String setId;
  final String secret;
  final String serverUrl;

  /// Reads a link, or only its part from `join=` on. `null` when [text] is
  /// not an invitation.
  static SyncInvite? parse(String text) {
    final at = text.indexOf(_marker);
    if (at < 0) return null;
    // Messengers like to glue things to the end of a link.
    final body = text
        .substring(at + _marker.length)
        .trim()
        .split(RegExp(r'\s'))[0];
    final first = body.indexOf('.');
    final second = first < 0 ? -1 : body.indexOf('.', first + 1);
    if (second < 0) return null;
    final setId = body.substring(0, first);
    final secret = body.substring(first + 1, second);
    final String rawServer;
    try {
      rawServer = Uri.decodeComponent(body.substring(second + 1));
    } on ArgumentError {
      return null;
    }
    final server = normalizeServerUrl(rawServer);
    if (!_id.hasMatch(setId) || secret.length < 16 || server == null) {
      return null;
    }
    return SyncInvite(setId: setId, secret: secret, serverUrl: server);
  }

  /// Set ids are UUIDs; the link only needs them to be free of dots.
  static final _id = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  /// The link that opens the web app at [webAppUrl] with this invitation.
  String link(String webAppUrl) {
    final base = webAppUrl.split('#')[0];
    return '$base#$_marker$setId.$secret.${Uri.encodeComponent(serverUrl)}';
  }
}

/// A server address as it is stored and sent: with scheme, without a slash
/// at the end. `https://` is assumed when none is written. `null` when
/// [input] is no usable address.
String? normalizeServerUrl(String input) {
  var text = input.trim();
  if (text.isEmpty) return null;
  if (!text.contains('://')) text = 'https://$text';
  final uri = Uri.tryParse(text);
  if (uri == null || uri.host.isEmpty) return null;
  if (uri.scheme != 'https' && uri.scheme != 'http') return null;
  if (uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty) return null;
  return text.replaceAll(RegExp(r'/+$'), '');
}
