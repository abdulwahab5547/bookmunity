/// Web keeps no book files. The account's IndexedDB database
/// (`bookmunity_<uid>`) is left in the browser; no one can open it once the
/// account is gone.
Future<void> deleteLocalAccountFiles(
  String uid, {
  String? documentsPath,
}) async {}
