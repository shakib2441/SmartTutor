function createTutorCommentPostHandler(pool) {
    return async (req, res) => {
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

            const tutor = await pool.query(
                'SELECT id FROM tutors WHERE id = $1',
                [tutorId]
            );

            if (tutor.rows.length === 0) {
                return res.status(404).json({
                    success: false,
                    message: 'Tutor not found',
                });
            }

            const result = await pool.query(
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
            const user = await pool.query(
                'SELECT full_name FROM users WHERE id = $1',
                [userId]
            );
            const responseComment = {
                ...comment,
                author: user.rows[0].full_name,
                likes: 0,
                dislikes: 0,
                mine: null,
            };

            req.app.get('io')
                .to(`tutor:${tutorId}`)
                .emit('comment:created', {
                    ...responseComment,
                    tutorId,
                });

            return res.status(201).json({
                success: true,
                comment: responseComment,
            });
        } catch (error) {
            console.error('Add tutor comment failed:', error.message);

            return res.status(500).json({
                success: false,
                message: 'Failed to add comment',
            });
        }
    };
}

module.exports = { createTutorCommentPostHandler };
