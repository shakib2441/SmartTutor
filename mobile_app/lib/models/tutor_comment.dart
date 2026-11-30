enum Reaction { like, dislike }

class TutorComment {
  final String id, author, text;
  final DateTime createdAt;
  int likes, dislikes;
  Reaction? mine;

  TutorComment({
    required this.id,
    required this.author,
    required this.text,
    required this.createdAt,
    this.likes = 0,
    this.dislikes = 0,
    this.mine,
  });

  static TutorComment? tryParse(Object? value) {
    if (value is! Map) return null;
    final json = Map<String, dynamic>.from(value);
    final id = json['id']?.toString();
    final createdAt = DateTime.tryParse(json['createdAt']?.toString() ?? '');
    if (id == null || id.isEmpty || createdAt == null) return null;
    final mineValue = json['mine']?.toString();
    return TutorComment(
      id: id,
      author: json['author']?.toString() ?? 'Unknown',
      text: json['text']?.toString() ?? '',
      createdAt: createdAt,
      likes: _commentInt(json['likes']),
      dislikes: _commentInt(json['dislikes']),
      mine: mineValue == 'like'
          ? Reaction.like
          : mineValue == 'dislike'
          ? Reaction.dislike
          : null,
    );
  }
}

int _commentInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}
