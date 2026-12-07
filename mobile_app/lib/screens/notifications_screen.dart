import 'dart:async';

import 'package:flutter/material.dart';

import '../models/in_app_notification.dart';
import '../services/notification_service.dart';
import '../widgets/animated_button_interaction.dart';

class NotificationBellButton extends StatelessWidget {
  const NotificationBellButton({
    required this.count,
    required this.onPressed,
    super.key,
  });

  final int count;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Notifications',
    onPressed: onPressed,
    icon: SizedBox(
      width: 30,
      height: 30,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          const Align(
            alignment: Alignment.center,
            child: Icon(Icons.notifications_outlined),
          ),
          if (count > 0)
            Positioned(
              top: -3,
              right: -5,
              child: Container(
                constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                padding: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.error,
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Text(
                  count > 99 ? '99+' : '$count',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({
    required this.service,
    this.unreadCount = 0,
    this.onUnreadCountChanged,
    this.onOpenNotification,
    super.key,
  });

  final NotificationService service;
  final int unreadCount;
  final Future<void> Function()? onUnreadCountChanged;
  final ValueChanged<InAppNotification>? onOpenNotification;

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  static const _pageSize = 20;

  final _scrollController = ScrollController();
  final _items = <InAppNotification>[];
  final _realtimeIds = <String>{};
  StreamSubscription<InAppNotification>? _realtimeSubscription;
  String? _nextCursor;
  String? _error;
  String? _paginationError;
  int _unreadCount = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _markingAll = false;

  @override
  void initState() {
    super.initState();
    _unreadCount = widget.unreadCount;
    _scrollController.addListener(_checkScroll);
    _realtimeSubscription = widget.service.realtimeNotifications.listen(
      _addRealtimeNotification,
    );
    _loadFirstPage();
  }

  @override
  void didUpdateWidget(covariant NotificationsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.unreadCount != widget.unreadCount) {
      _unreadCount = widget.unreadCount;
    }
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_checkScroll)
      ..dispose();
    _realtimeSubscription?.cancel();
    super.dispose();
  }

  Future<void> _loadFirstPage() async {
    setState(() {
      _loading = true;
      _error = null;
      _paginationError = null;
    });
    try {
      final page = await widget.service.list(limit: _pageSize);
      if (!mounted) return;
      final mergedById = <String, InAppNotification>{
        for (final notification in page.notifications)
          notification.id: notification,
      };
      for (final notification in _items) {
        if (_realtimeIds.contains(notification.id)) {
          mergedById.putIfAbsent(notification.id, () => notification);
        }
      }
      final mergedItems = mergedById.values.toList()
        ..sort(_compareNotifications);
      setState(() {
        final unreadOnPage = mergedItems
            .where((notification) => !notification.isRead)
            .length;
        _items
          ..clear()
          ..addAll(mergedItems);
        if (unreadOnPage > _unreadCount) _unreadCount = unreadOnPage;
        _nextCursor = page.nextCursor;
        _loading = false;
      });
    } on NotificationServiceException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    final cursor = _nextCursor;
    if (_loadingMore || _loading || cursor == null) return;
    setState(() {
      _loadingMore = true;
      _paginationError = null;
    });
    try {
      final page = await widget.service.list(limit: _pageSize, before: cursor);
      if (!mounted) return;
      setState(() {
        for (final notification in page.notifications) {
          if (_items.every((item) => item.id != notification.id)) {
            _items.add(notification);
          }
        }
        _nextCursor = page.nextCursor;
        _loadingMore = false;
      });
    } on NotificationServiceException catch (error) {
      if (!mounted) return;
      setState(() {
        _paginationError = error.message;
        _loadingMore = false;
      });
    }
  }

  void _checkScroll() {
    if (_scrollController.position.extentAfter < 300) _loadMore();
  }

  void _addRealtimeNotification(InAppNotification notification) {
    if (!mounted || _items.any((item) => item.id == notification.id)) return;
    _realtimeIds.add(notification.id);
    setState(() {
      _items.insert(0, notification);
      if (!notification.isRead) _unreadCount++;
    });
  }

  Future<void> _markRead(InAppNotification notification) async {
    if (notification.isRead) return;
    try {
      await widget.service.markRead(notification.id);
      if (!mounted) return;
      setState(() {
        final index = _items.indexWhere((item) => item.id == notification.id);
        if (index >= 0) _items[index] = _items[index].copyWith(isRead: true);
        _unreadCount = (_unreadCount - 1).clamp(0, 1 << 31).toInt();
      });
      await widget.onUnreadCountChanged?.call();
    } on NotificationServiceException catch (error) {
      if (mounted) _showError(error.message);
    }
  }

  Future<void> _markAllRead() async {
    if (_markingAll || _unreadCount == 0) return;
    setState(() => _markingAll = true);
    try {
      await widget.service.markAllRead();
      if (!mounted) return;
      setState(() {
        for (var index = 0; index < _items.length; index++) {
          _items[index] = _items[index].copyWith(isRead: true);
        }
        _unreadCount = 0;
        _markingAll = false;
      });
      await widget.onUnreadCountChanged?.call();
    } on NotificationServiceException catch (error) {
      if (!mounted) return;
      setState(() => _markingAll = false);
      _showError(error.message);
    }
  }

  Future<void> _open(InAppNotification notification) async {
    await _markRead(notification);
    if (mounted) widget.onOpenNotification?.call(notification);
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Notifications'),
      actions: [
        TextButton(
          onPressed: _markingAll || _unreadCount == 0 ? null : _markAllRead,
          child: _markingAll
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Mark all read'),
        ),
      ],
    ),
    body: _body(),
  );

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              AnimatedButtonInteraction(
                child: FilledButton(
                  onPressed: _loadFirstPage,
                  child: const Text('Try again'),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 140),
          Icon(Icons.notifications_none, size: 52, color: Colors.black45),
          SizedBox(height: 12),
          Center(child: Text('You’re all caught up')),
        ],
      );
    }

    return RefreshIndicator(
      onRefresh: _loadFirstPage,
      child: ListView.builder(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _items.length + (_nextCursor == null ? 0 : 1),
        itemBuilder: (context, index) {
          if (index == _items.length) {
            if (_paginationError != null) {
              return TextButton(
                onPressed: _loadMore,
                child: Text(_paginationError!),
              );
            }
            return const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          final item = _items[index];
          return ListTile(
            leading: Icon(
              item.relatedEntityType == 'booking'
                  ? Icons.event_note_outlined
                  : Icons.chat_bubble_outline,
              color: item.isRead
                  ? Theme.of(context).colorScheme.onSurfaceVariant
                  : Theme.of(context).colorScheme.primary,
            ),
            title: Text(
              item.title,
              style: TextStyle(
                fontWeight: item.isRead ? FontWeight.w500 : FontWeight.w700,
              ),
            ),
            subtitle: Text('${item.message}\n${_formatDate(item.createdAt)}'),
            isThreeLine: true,
            trailing: item.isRead
                ? null
                : Icon(
                    Icons.circle,
                    size: 10,
                    color: Theme.of(context).colorScheme.primary,
                  ),
            onTap: () => _open(item),
          );
        },
      ),
    );
  }

  String _formatDate(DateTime value) {
    final local = value.toLocal();
    final date = '${local.day}/${local.month}/${local.year}';
    final hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
    final minute = local.minute.toString().padLeft(2, '0');
    final period = local.hour < 12 ? 'AM' : 'PM';
    return '$date · $hour:$minute $period';
  }

  int _compareNotifications(InAppNotification left, InAppNotification right) {
    final leftId = int.tryParse(left.id);
    final rightId = int.tryParse(right.id);
    if (leftId != null && rightId != null) {
      return rightId.compareTo(leftId);
    }
    return right.createdAt.compareTo(left.createdAt);
  }
}
