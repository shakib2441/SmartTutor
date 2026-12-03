class InAppNotification {
  const InAppNotification({
    required this.id,
    required this.type,
    required this.title,
    required this.message,
    required this.relatedEntityType,
    required this.relatedEntityId,
    required this.isRead,
    required this.createdAt,
    this.relatedTutorId,
  });

  final String id;
  final String type;
  final String title;
  final String message;
  final String relatedEntityType;
  final String relatedEntityId;
  final int? relatedTutorId;
  final bool isRead;
  final DateTime createdAt;

  factory InAppNotification.fromJson(Map<String, dynamic> json) {
    final createdAtValue = json['created_at'] ?? json['createdAt'];
    final createdAt = createdAtValue is String
        ? DateTime.tryParse(createdAtValue)
        : null;
    final relatedTutorId = int.tryParse(
      json['related_tutor_id']?.toString() ?? '',
    );
    if (createdAt == null ||
        json['id'] == null ||
        json['type'] is! String ||
        json['title'] is! String ||
        json['message'] is! String ||
        json['related_entity_type'] is! String ||
        json['related_entity_id'] == null ||
        json['is_read'] is! bool) {
      throw const FormatException('Invalid notification data.');
    }

    return InAppNotification(
      id: json['id'].toString(),
      type: json['type'] as String,
      title: json['title'] as String,
      message: json['message'] as String,
      relatedEntityType: json['related_entity_type'] as String,
      relatedEntityId: json['related_entity_id'].toString(),
      relatedTutorId: relatedTutorId,
      isRead: json['is_read'] as bool,
      createdAt: createdAt,
    );
  }

  static InAppNotification? tryParse(Object? value) {
    if (value is! Map) return null;
    try {
      return InAppNotification.fromJson(Map<String, dynamic>.from(value));
    } on FormatException {
      return null;
    }
  }

  InAppNotification copyWith({bool? isRead}) => InAppNotification(
    id: id,
    type: type,
    title: title,
    message: message,
    relatedEntityType: relatedEntityType,
    relatedEntityId: relatedEntityId,
    relatedTutorId: relatedTutorId,
    isRead: isRead ?? this.isRead,
    createdAt: createdAt,
  );
}

class NotificationPage {
  const NotificationPage({
    required this.notifications,
    required this.nextCursor,
  });

  final List<InAppNotification> notifications;
  final String? nextCursor;

  factory NotificationPage.fromJson(Map<String, dynamic> json) {
    final rows = json['notifications'];
    if (json['success'] != true || rows is! List) {
      throw const FormatException('Invalid notification list response.');
    }
    return NotificationPage(
      notifications: rows
          .map(
            (row) => InAppNotification.fromJson(
              Map<String, dynamic>.from(row as Map),
            ),
          )
          .toList(),
      nextCursor: json['nextCursor']?.toString(),
    );
  }
}
