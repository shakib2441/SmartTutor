function createCommentReactionHandler(pool) {
    return async (req, res) => {
        const commentId = Number(req.params.id);
        const userId = Number(req.auth.sub);
        const reaction = req.body.reaction;

        if (!Number.isSafeInteger(commentId) || commentId < 1) {
            return res.status(400).json({
                success: false,
                message: 'Invalid comment ID',
            });
        }

        if (!['like', 'dislike'].includes(reaction)) {
            return res.status(400).json({
                success: false,
                message: 'Reaction must be like or dislike',
            });
        }

        let client;

        try {
            client = await pool.connect();
            await client.query('BEGIN');

            // Serialize concurrent reaction changes for this comment.
            const commentResult = await client.query(
                `SELECT id, tutor_id
                 FROM tutor_comments
                 WHERE id = $1
                 FOR UPDATE`,
                [commentId]
            );

            if (commentResult.rows.length === 0) {
                await client.query('ROLLBACK');

                return res.status(404).json({
                    success: false,
                    message: 'Comment not found',
                });
            }

            const existing = await client.query(
                `SELECT reaction_type
                 FROM comment_reactions
                 WHERE comment_id = $1 AND user_id = $2`,
                [commentId, userId]
            );

            if (existing.rows.length > 0 &&
                existing.rows[0].reaction_type === reaction) {
                await client.query(
                    `DELETE FROM comment_reactions
                     WHERE comment_id = $1 AND user_id = $2`,
                    [commentId, userId]
                );
            } else {
                await client.query(
                    `INSERT INTO comment_reactions
                        (comment_id, user_id, reaction_type)
                     VALUES ($1, $2, $3)
                     ON CONFLICT (comment_id, user_id)
                     DO UPDATE SET
                        reaction_type = EXCLUDED.reaction_type,
                        created_at = NOW()`,
                    [commentId, userId, reaction]
                );
            }

            const result = await client.query(
                `SELECT
                    c.id::text AS id,
                    u.full_name AS author,
                    c.comment_text AS text,
                    c.created_at AS "createdAt",
                    COUNT(r.id) FILTER (
                        WHERE r.reaction_type = 'like'
                    )::int AS likes,
                    COUNT(r.id) FILTER (
                        WHERE r.reaction_type = 'dislike'
                    )::int AS dislikes,
                    mine.reaction_type AS mine
                 FROM tutor_comments c
                 JOIN users u ON u.id = c.user_id
                 LEFT JOIN comment_reactions r
                    ON r.comment_id = c.id
                 LEFT JOIN comment_reactions mine
                    ON mine.comment_id = c.id
                    AND mine.user_id = $2
                 WHERE c.id = $1
                 GROUP BY c.id, u.full_name, mine.reaction_type`,
                [commentId, userId]
            );

            const updatedComment = result.rows[0];
            await client.query('COMMIT');

            const reactionUpdate = {
                commentId: updatedComment.id,
                tutorId: commentResult.rows[0].tutor_id,
                likes: updatedComment.likes,
                dislikes: updatedComment.dislikes,
            };

            try {
                req.app.get('io')
                    .to(`tutor:${reactionUpdate.tutorId}`)
                    .emit('comment:reaction_updated', reactionUpdate);
            } catch (broadcastError) {
                // A realtime delivery issue must not turn a committed REST
                // reaction into an apparent failure for the acting user.
                console.error(
                    'Comment reaction broadcast failed:',
                    broadcastError.message
                );
            }

            return res.json({
                success: true,
                comment: updatedComment,
            });
        } catch (error) {
            if (client) {
                await client.query('ROLLBACK').catch(() => { });
            }

            console.error('Comment reaction failed:', error.message);

            return res.status(500).json({
                success: false,
                message: 'Failed to update reaction',
            });
        } finally {
            if (client) {
                client.release();
            }
        }
    };
}

module.exports = { createCommentReactionHandler };
