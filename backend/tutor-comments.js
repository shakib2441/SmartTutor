const { emitNotification, insertNotification } = require('./notifications');

function createTutorCommentPostHandler(pool) {
    return async (req, res) => {
        let client;
        let transactionOpen = false;
        try {
            const tutorId = Number(req.params.id);
            const userId = Number(req.auth.sub);
            const text = typeof req.body.text === 'string'
                ? req.body.text.trim()
                : '';

            if (!Number.isInteger(tutorId) || tutorId < 1) {
                return res.status(400).json({
                    success: false,
                    message: 'Invalid tutor ID',
                });
            }

            if (!text || text.length > 1000) {
                return res.status(400).json({
                    success: false,
                    message: 'Comment must contain 1 to 1000 characters',
                });
            }

            client = await pool.connect();
            await client.query('BEGIN');
            transactionOpen = true;
            const tutor = await client.query(
                `SELECT t.id, t.user_id, u.role AS owner_role
                 FROM tutors t
                 LEFT JOIN users u ON u.id = t.user_id
                 WHERE t.id = $1
                 FOR SHARE OF t`,
                [tutorId]
            );

            if (tutor.rows.length === 0) {
                await client.query('ROLLBACK');
                transactionOpen = false;
                return res.status(404).json({
                    success: false,
                    message: 'Tutor not found',
                });
            }

            const result = await client.query(
                `INSERT INTO tutor_comments
                    (tutor_id, user_id, comment_text)
                 VALUES ($1, $2, $3)
                 RETURNING
                    id::text AS id,
                    comment_text AS text,
                    created_at AS "createdAt"`,
                [tutorId, userId, text]
            );

            const comment = result.rows[0];
            const user = await client.query(
                'SELECT full_name FROM users WHERE id = $1',
                [userId]
            );
            const tutorOwnerId = tutor.rows[0].user_id;
            const notification = tutorOwnerId != null &&
                    tutor.rows[0].owner_role === 'tutor' &&
                    Number(tutorOwnerId) !== userId
                ? await insertNotification(client, {
                    recipientUserId: tutorOwnerId,
                    type: 'tutor_comment',
                    title: 'New tutor profile comment',
                    message: `${user.rows[0].full_name} commented on your tutor profile.`,
                    relatedEntityType: 'tutor_comment',
                    relatedEntityId: comment.id,
                    relatedTutorId: tutorId,
                })
                : null;
            const responseComment = {
                ...comment,
                author: user.rows[0].full_name,
                likes: 0,
                dislikes: 0,
                mine: null,
            };

            await client.query('COMMIT');
            transactionOpen = false;
            const io = req.app.get('io');
            try {
                io?.to(`tutor:${tutorId}`)
                    .emit('comment:created', {
                        ...responseComment,
                        tutorId,
                    });
            } catch (broadcastError) {
                console.error('Comment realtime broadcast failed:', broadcastError.message);
            }
            try {
                emitNotification(io, notification);
            } catch (broadcastError) {
                console.error('Comment notification broadcast failed:', broadcastError.message);
            }

            return res.status(201).json({
                success: true,
                comment: responseComment,
            });
        } catch (error) {
            if (client && transactionOpen) {
                try {
                    await client.query('ROLLBACK');
                } catch (rollbackError) {
                    console.error('Comment transaction rollback failed:', rollbackError.message);
                }
            }
            console.error('Add tutor comment failed:', error.message);

            return res.status(500).json({
                success: false,
                message: 'Failed to add comment',
            });
        } finally {
            client?.release();
        }
    };
}

module.exports = { createTutorCommentPostHandler };
