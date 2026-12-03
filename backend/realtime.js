const jwt = require('jsonwebtoken');

const JWT_ISSUER = 'smarttutor-api';
const JWT_AUDIENCE = 'smarttutor-app';

function attachRealtimeHandlers(io, pool, jwtSecret) {
    io.use((socket, next) => {
        const token = socket.handshake.auth?.token;

        if (typeof token !== 'string' || token.trim().length === 0) {
            return next(new Error('Authentication token is required'));
        }

        let decoded;
        try {
            decoded = jwt.verify(token.trim(), jwtSecret, {
                issuer: JWT_ISSUER,
                audience: JWT_AUDIENCE,
            });
        } catch (error) {
            return next(new Error(
                error.name === 'TokenExpiredError'
                    ? 'Authentication token has expired'
                    : 'Invalid authentication token'
            ));
        }

        if (
            typeof decoded === 'string' ||
            typeof decoded.sub !== 'string' ||
            !/^[1-9][0-9]*$/.test(decoded.sub)
        ) {
            return next(new Error('Invalid authentication token'));
        }

        const userId = Number(decoded.sub);
        if (!Number.isSafeInteger(userId)) {
            return next(new Error('Invalid authentication token'));
        }

        socket.data.userId = userId;
        next();
    });

    io.on('connection', (socket) => {
        // The authenticated JWT determines this private per-user notification room.
        socket.join(`user:${socket.data.userId}`);

        socket.on('tutor:join', async (tutorId, acknowledge) => {
            if (typeof acknowledge !== 'function') return;

            if (!Number.isSafeInteger(tutorId) || tutorId < 1) {
                return acknowledge({
                    success: false,
                    code: 'INVALID_TUTOR_ID',
                    message: 'Tutor ID must be a positive integer.',
                });
            }

            try {
                const tutor = await pool.query(
                    'SELECT id FROM tutors WHERE id = $1',
                    [tutorId]
                );

                if (tutor.rows.length === 0) {
                    return acknowledge({
                        success: false,
                        code: 'TUTOR_NOT_FOUND',
                        message: 'Tutor not found.',
                    });
                }

                await socket.join(`tutor:${tutorId}`);
                acknowledge({ success: true });
            } catch (error) {
                console.error('Tutor room authorization failed:', error.message);
                acknowledge({
                    success: false,
                    code: 'ROOM_JOIN_FAILED',
                    message: 'Could not authorize tutor room.',
                });
            }
        });

        socket.on('tutor:leave', async (tutorId, acknowledge) => {
            if (typeof acknowledge !== 'function') return;

            if (!Number.isSafeInteger(tutorId) || tutorId < 1) {
                return acknowledge({
                    success: false,
                    code: 'INVALID_TUTOR_ID',
                    message: 'Tutor ID must be a positive integer.',
                });
            }

            try {
                await socket.leave(`tutor:${tutorId}`);
                acknowledge({ success: true });
            } catch (error) {
                console.error('Tutor room leave failed:', error.message);
                acknowledge({
                    success: false,
                    code: 'ROOM_LEAVE_FAILED',
                    message: 'Could not leave tutor room.',
                });
            }
        });
    });
}

module.exports = { attachRealtimeHandlers };
