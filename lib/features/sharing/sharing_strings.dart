/// Texts of sharing a set (drafts 6.1 to 6.3).
abstract final class SharingStrings {
  // ------------------------------------------------------------ entry points
  static const share = 'Teilen';
  static const shared = 'geteilt';

  // ---------------------------------------------------------- 6.1 first time
  static String shareTitle(String set) => '$set teilen';
  static const shareIntro =
      'Wer das Set bekommt, trägt in dieselbe Liste ein. Geteilt wird nur '
      'dieses Set.';
  static const emptyScene = 'Noch niemand in der Szene';
  static String things(int n) => n == 1 ? '1 Sache' : '$n Sachen';

  static const whatGoes = 'Was geht mit?';
  static const fromNow = 'Nur ab jetzt';
  static const fromNowHint = 'Bisherige Einträge bleiben auf diesem Gerät.';
  static const withEvening = 'Heutigen Abend mitgeben';
  static String eveningHint(int n, String since) => switch (n) {
    0 => 'Keine Einträge seit $since',
    1 => '1 Eintrag seit $since',
    _ => '$n Einträge seit $since',
  };

  static const how = 'Wie?';
  static const sendFile = 'Als Datei senden';
  static const sendFileFirstHint = 'geht ohne Netz · über das Teilen-Menü';
  static const notEncrypted =
      'Die Datei ist nicht verschlüsselt. Gib sie nur denen, die mitschreiben '
      'sollen.';

  // -------------------------------------------------------------- 6.2 shared
  static String sharedTitle(String set) => '$set ist geteilt';
  static String sharedSince(String when) => 'seit $when';
  static const sendFileHint = 'der ganze Stand, geht ohne Netz';
  static const readFile = 'Datei einlesen';
  static const readFileHint = 'Stand von einem anderen Gerät';
  static const bothWays =
      'Ohne Netz: Datei hin und zurück senden, dann stehen beide Geräte '
      'gleich.';
  static const stopHint =
      'Teilen beenden löst nur dieses Gerät. Die Einträge bleiben hier.';
  static const stop = 'Teilen beenden';
  static String stopQuestion(String set) => 'Teilen von „$set“ beenden?';
  static const stopBody =
      'Dieses Gerät gleicht das Set nicht mehr ab. Alles bleibt hier, auf den '
      'anderen Geräten ändert sich nichts.';
  static const stopped = 'Teilen beendet';
  static const sent = 'Set-Datei erstellt';
  static const sendFailed = 'Senden fehlgeschlagen';
  static const busy = 'Datei wird vorbereitet';

  // ---------------------------------------------------------------- 6.3 join
  static String joinTitle(String set) => '$set beitreten';
  static String mergeTitle(String set) => '$set abgleichen';
  static String fromFile(int entries) => switch (entries) {
    0 => 'aus Datei · keine Einträge',
    1 => 'aus Datei · 1 Eintrag',
    _ => 'aus Datei · $entries Einträge',
  };
  static String namesKnown(int n) => n == 1
      ? 'Einen Namen gibt es hier schon'
      : '${_count(n)} Namen gibt es hier schon';
  static const sameQuestion = 'Dieselbe Person, dieselbe Sache?';
  static String localEntries(int n) => switch (n) {
    0 => 'keine Einträge',
    1 => '1 Eintrag',
    _ => '$n Einträge',
  };
  static const samePerson = 'Dieselbe';
  static const otherPerson = 'Andere';
  static const sameThing = 'Dasselbe';
  static const otherThing = 'Anderes';
  static const sameLead = 'Dieselbe:';
  static const sameBody =
      ' Die Einträge von hier laufen unter dem geteilten Namen weiter. Sie '
      'bleiben auf diesem Gerät und zählen mit. Das lässt sich nicht '
      'zurücknehmen.';
  static const otherLead = 'Andere:';
  static const otherBody = ' Beide stehen nebeneinander.';
  static String open(int n) =>
      n == 1 ? 'Noch 1 Antwort offen' : 'Noch $n Antworten offen';
  static const join = 'Beitreten';
  static const merge = 'Abgleichen';

  /// Read for a row: "Jacke, Person, 12 Einträge".
  static String rowSemantics(
    String name,
    int entries, {
    required bool person,
  }) => '$name, ${person ? 'Person' : 'Sache'}, ${localEntries(entries)}';

  // ------------------------------------------------------------------ result
  static String joined(String set) => '„$set“ beigetreten';
  static String merged(String set, int taken) => switch (taken) {
    0 => '„$set“ abgeglichen: nichts Neues',
    1 => '„$set“ abgeglichen: 1 Änderung',
    _ => '„$set“ abgeglichen: $taken Änderungen',
  };
  static const notASetFile = 'Das ist keine Set-Datei.';
  static const readFailed = 'Einlesen fehlgeschlagen';

  static String _count(int n) => switch (n) {
    2 => 'Zwei',
    3 => 'Drei',
    4 => 'Vier',
    5 => 'Fünf',
    _ => '$n',
  };
}
