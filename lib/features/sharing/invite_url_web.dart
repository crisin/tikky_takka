import 'package:web/web.dart' as web;

String? takeInviteFromUrl() {
  final location = web.window.location;
  final hash = location.hash;
  if (!hash.contains('join=')) return null;
  // The secret sits in the address: take it out of the bar and the history.
  web.window.history.replaceState(
    null,
    '',
    '${location.pathname}${location.search}',
  );
  return hash;
}
