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

  TutorComment withReactionCounts({
    required int likes,
    required int dislikes,
  }) => TutorComment(
    id: id,
    author: author,
    text: text,
    createdAt: createdAt,
    likes: likes,
    dislikes: dislikes,
    mine: mine,
  );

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

class TutorReactionUpdate {
  final String commentId;
  final int tutorId;
  final int likes;
  final int dislikes;

  const TutorReactionUpdate({
    required this.commentId,
    required this.tutorId,
    required this.likes,
    required this.dislikes,
  });

  @override
  bool operator ==(Object other) =>
      other is TutorReactionUpdate &&
      other.commentId == commentId &&
      other.tutorId == tutorId &&
      other.likes == likes &&
      other.dislikes == dislikes;

  @override
  int get hashCode => Object.hash(commentId, tutorId, likes, dislikes);

  static TutorReactionUpdate? tryParse(Object? value) {
    if (value is! Map) return null;
    final commentId = value['commentId']?.toString();
    final tutorId = _commentIntOrNull(value['tutorId']);
    final likes = _nonNegativeCommentInt(value['likes']);
    final dislikes = _nonNegativeCommentInt(value['dislikes']);
    if (commentId == null ||
        commentId.isEmpty ||
        tutorId == null ||
        tutorId < 1 ||
        likes == null ||
        dislikes == null) {
      return null;
    }
    return TutorReactionUpdate(
      commentId: commentId,
      tutorId: tutorId,
      likes: likes,
      dislikes: dislikes,
    );
  }
}

int _commentInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

int? _nonNegativeCommentInt(Object? value) {
  final parsed = _commentIntOrNull(value);
  return parsed != null && parsed >= 0 ? parsed : null;
}

int? _commentIntOrNull(Object? value) {
  if (value is int) return value;
  if (value is num && value.isFinite && value == value.toInt()) {
    return value.toInt();
  }
  if (value is String) return int.tryParse(value.trim());
  return null;
}
