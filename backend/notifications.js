const MAX_BIGINT = '9223372036854775807';

function isPositiveBigint(value) {
    const text = String(value ?? '');
    return /^[1-9]\d{0,18}$/.test(text) &&
        (text.length < MAX_BIGINT.length || text <= MAX_BIGINT);
}

async function insertNotification(db, {
    recipientUserId,
    type,
    title,
    message,
    relatedEntityType,
    relatedEntityId,
    relatedTutorId = null,
}) {
    const result = await db.query(
        `INSERT INTO notifications
            (recipient_user_id, type, title, message,
             related_entity_type, related_entity_id, related_tutor_id)
         VALUES ($1, $2, $3, $4, $5, $6, $7)
         ON CONFLICT (
             recipient_user_id, type, related_entity_type, related_entity_id
         ) DO NOTHING
         RETURNING id::text AS id,
                   recipient_user_id::text AS recipient_user_id,
                   type, title, message,
                   related_entity_type, related_entity_id::text AS related_entity_id,
                   related_tutor_id, is_read, created_at`,
        [
            recipientUserId,
            type,
            title,
            message,
            relatedEntityType,
            relatedEntityId,
            relatedTutorId,
        ]
    );
    return result.rows[0] ?? null;
}

function emitNotification(io, notification) {
    if (!io || !notification) return;
    io.to(`user:${notification.recipient_user_id}`).emit('notification:new', {
        notification,
    });
}

function createNotificationHandlers(pool) {
    return {
        async list(req, res) {
            const userId = req.auth.sub;
            const limitValue = req.query?.limit;
            const cursorValue = req.query?.before;
            const limit = limitValue == null ? 20 : Number(limitValue);
            if (!Number.isInteger(limit) || limit < 1 || limit > 50) {
                return res.status(400).json({
                    success: false,
                    message: 'Limit must be an integer between 1 and 50.',
                });
            }
            if (cursorValue != null && !isPositiveBigint(cursorValue)) {
                return res.status(400).json({
                    success: false,
                    message: 'Before must be a positive notification ID.',
                });
            }

            try {
                const result = await pool.query(
                    `SELECT id::text AS id, type, title, message,
                            related_entity_type,
                            related_entity_id::text AS related_entity_id,
                            related_tutor_id, is_read, created_at
                     FROM notifications
                     WHERE recipient_user_id = $1
                       AND ($2::bigint IS NULL OR id < $2::bigint)
                     ORDER BY id DESC
                     LIMIT $3`,
                    [userId, cursorValue ?? null, limit + 1]
                );
                const hasMore = result.rows.length > limit;
                const notifications = result.rows.slice(0, limit);
                return res.json({
                    success: true,
                    notifications,
                    nextCursor: hasMore
                        ? notifications[notifications.length - 1].id
                        : null,
                });
            } catch (error) {
                console.error('List notifications failed:', error.message);
                return res.status(500).json({
                    success: false,
                    message: 'Could not load notifications.',
                });
            }
        },

        async unreadCount(req, res) {
            try {
                const result = await pool.query(
                    `SELECT COUNT(*)::int AS count
                     FROM notifications
                     WHERE recipient_user_id = $1 AND is_read = FALSE`,
                    [req.auth.sub]
                );
                return res.json({
                    success: true,
                    unreadCount: result.rows[0].count,
                });
            } catch (error) {
                console.error('Count unread notifications failed:', error.message);
                return res.status(500).json({
                    success: false,
                    message: 'Could not load unread notification count.',
                });
            }
        },

        async markRead(req, res) {
            const id = String(req.params.id ?? '');
            if (!isPositiveBigint(id)) {
                return res.status(400).json({
                    success: false,
                    message: 'Invalid notification ID.',
                });
            }

            try {
                const result = await pool.query(
                    `UPDATE notifications
                     SET is_read = TRUE
                     WHERE id = $1 AND recipient_user_id = $2
                     RETURNING id::text AS id, is_read`,
                    [id, req.auth.sub]
                );
                if (!result.rows.length) {
                    return res.status(404).json({
                        success: false,
                        message: 'Notification not found.',
                    });
                }
                return res.json({
                    success: true,
                    notification: result.rows[0],
                });
            } catch (error) {
                console.error('Mark notification read failed:', error.message);
                return res.status(500).json({
                    success: false,
                    message: 'Could not update notification.',
                });
            }
        },

        async markAllRead(req, res) {
            try {
                const result = await pool.query(
                    `UPDATE notifications
                     SET is_read = TRUE
                     WHERE recipient_user_id = $1 AND is_read = FALSE`,
                    [req.auth.sub]
                );
                return res.json({
                    success: true,
                    updatedCount: result.rowCount,
                });
            } catch (error) {
                console.error('Mark all notifications read failed:', error.message);
                return res.status(500).json({
                    success: false,
                    message: 'Could not update notifications.',
                });
            }
        },
    };
}

module.exports = {
    createNotificationHandlers,
    emitNotification,
    insertNotification,
    isPositiveBigint,
};
