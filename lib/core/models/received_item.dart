enum ReceivedItemType { text, link, file }

class ReceivedItem {
  final String id;
  final String senderAlias;
  final String content; // Pure text content or file path (NO sender prefix)
  final String? fileName;
  final int? fileSize;
  final ReceivedItemType type;
  final DateTime timestamp;

  ReceivedItem({
    required this.id,
    required this.senderAlias,
    required this.content,
    this.fileName,
    this.fileSize,
    required this.type,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();

  bool get isLink =>
      type == ReceivedItemType.link ||
      (type == ReceivedItemType.text && extractUrl(content) != null);

  String? get url => extractUrl(content);

  static String? extractUrl(String text) {
    final regExp = RegExp(r'(https?:\/\/[^\s]+)', caseSensitive: false);
    final match = regExp.firstMatch(text.trim());
    return match?.group(0);
  }
}
