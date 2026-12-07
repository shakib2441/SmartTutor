const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;
const TIME = /^(0?[1-9]|1[0-2]):[0-5]\d [AP]M$/;
const { emitNotification, insertNotification } = require('./notifications');

function createBookingHandlers(pool) {
    async function getBooking(db, id) {
        const result = await db.query(
            `SELECT b.id, b.student_user_id, b.tutor_id, b.subject, b.requested_date,
                    b.requested_time, b.message, b.status, b.tutor_response,
                    b.created_at, b.updated_at, s.full_name AS student_name,
                    t.name AS tutor_name, t.location, t.monthly_fee,
                    t.profile_image_key, t.profile_image_url
             FROM bookings b
             JOIN users s ON s.id = b.student_user_id
             JOIN tutors t ON t.id = b.tutor_id
             WHERE b.id = $1`,
            [id]
        );
        return result.rows[0];
    }

    return {
        async create(req, res) {
            const studentId = Number(req.auth.sub);
            if (req.auth.role !== 'student') {
                return res.status(403).json({ success: false, message: 'Only student accounts can request a tutor booking.' });
            }
            const { tutor_id: tutorId, subject, requested_date: date, requested_time: time, message } = req.body ?? {};
            if (!Number.isSafeInteger(tutorId) || tutorId < 1) {
                return res.status(400).json({ success: false, message: 'A valid tutor ID is required.' });
            }
            if (typeof date !== 'string' || !ISO_DATE.test(date) || !validDate(date)) {
                return res.status(400).json({ success: false, message: 'Choose a valid date in YYYY-MM-DD format.' });
            }
            if (typeof time !== 'string' || !TIME.test(time)) {
                return res.status(400).json({ success: false, message: 'Choose a valid time such as 5:00 PM.' });
            }
            if (typeof subject !== 'string' || subject.trim().length < 1 || subject.trim().length > 100) {
                return res.status(400).json({ success: false, message: 'Choose a valid subject.' });
            }
            if (message != null && (typeof message !== 'string' || message.trim().length > 500)) {
                return res.status(400).json({ success: false, message: 'The message must be 500 characters or fewer.' });
            }
            let client;
            let transactionOpen = false;
            try {
                client = await pool.connect();
                await client.query('BEGIN');
                transactionOpen = true;
                const tutor = await client.query(
                    `SELECT t.id, t.user_id, t.subject, t.is_available,
                            u.role AS owner_role
                     FROM tutors t
                     LEFT JOIN users u ON u.id = t.user_id
                     WHERE t.id = $1`,
                    [tutorId]
                );
                if (tutor.rows.length === 0) {
                    await client.query('ROLLBACK');
                    transactionOpen = false;
                    return res.status(404).json({ success: false, message: 'Tutor not found.' });
                }
                const rawTutorOwnerId = tutor.rows[0].user_id;
                const tutorOwnerId = Number(rawTutorOwnerId);
                if (
                    rawTutorOwnerId == null ||
                    !Number.isSafeInteger(tutorOwnerId) ||
                    tutorOwnerId < 1 ||
                    tutor.rows[0].owner_role !== 'tutor'
                ) {
                    await client.query('ROLLBACK');
                    transactionOpen = false;
                    return unownedTutorResponse(res);
                }
                if (tutorOwnerId === studentId) {
                    await client.query('ROLLBACK');
                    transactionOpen = false;
                    return res.status(400).json({ success: false, message: 'You cannot book your own tutor profile.' });
                }
                if (!tutor.rows[0].is_available) {
                    await client.query('ROLLBACK');
                    transactionOpen = false;
                    return res.status(409).json({ success: false, message: 'This tutor is not accepting new students right now.' });
                }
                if (tutor.rows[0].subject && tutor.rows[0].subject !== subject.trim()) {
                    await client.query('ROLLBACK');
                    transactionOpen = false;
                    return res.status(400).json({ success: false, message: 'Choose a subject taught by this tutor.' });
                }
                const inserted = await client.query(
                    `INSERT INTO bookings
                        (student_user_id, tutor_id, subject, requested_date, requested_time, message)
                     SELECT $1, $2::bigint, $3, $4::date, $5, $6
                     WHERE $4::date > CURRENT_DATE
                       AND EXISTS (
                           SELECT 1 FROM tutors
                           WHERE id = $2::integer AND user_id = $7
                       )
                       AND EXISTS (
                           SELECT 1 FROM users
                           WHERE id = $7 AND role = 'tutor'
                       )
                     RETURNING id`,
                    [studentId, tutorId, subject.trim(), date, time, message?.trim() || null, tutorOwnerId]
                );
                if (!inserted.rows.length) {
                    const currentOwner = await client.query(
                        `SELECT t.user_id, u.role AS owner_role
                         FROM tutors t LEFT JOIN users u ON u.id = t.user_id
                         WHERE t.id = $1`,
                        [tutorId]
                    );
                    const currentOwnerId = currentOwner.rows[0]?.user_id;
                    await client.query('ROLLBACK');
                    transactionOpen = false;
                    if (
                        currentOwnerId == null ||
                        Number(currentOwnerId) !== tutorOwnerId ||
                        currentOwner.rows[0]?.owner_role !== 'tutor'
                    ) {
                        return unownedTutorResponse(res);
                    }
                    return res.status(400).json({ success: false, message: 'Choose a future date.' });
                }
                const booking = await getBooking(client, inserted.rows[0].id);
                const notification = await insertNotification(client, {
                    recipientUserId: tutorOwnerId,
                    type: 'booking_request',
                    title: 'New booking request',
                    message: `${booking.subject} booking request for ${booking.requested_date} at ${booking.requested_time}.`,
                    relatedEntityType: 'booking',
                    relatedEntityId: booking.id,
                    relatedTutorId: tutorId,
                });
                await client.query('COMMIT');
                transactionOpen = false;
                const io = req.app.get('io');
                try {
                    io?.to(`user:${tutorOwnerId}`).emit('booking:new', { bookingId: Number(booking.id) });
                } catch (broadcastError) {
                    console.error('Booking request broadcast failed:', broadcastError.message);
                }
                try {
                    emitNotification(io, notification);
                } catch (broadcastError) {
                    console.error('Booking notification broadcast failed:', broadcastError.message);
                }
                return res.status(201).json({ success: true, booking });
            } catch (error) {
                if (client && transactionOpen) {
                    try {
                        await client.query('ROLLBACK');
                    } catch (rollbackError) {
                        console.error('Booking transaction rollback failed:', rollbackError.message);
                    }
                }
                if (error.code === '23505') {
                    return res.status(409).json({ success: false, message: 'That tutor already has a request for this time.' });
                }
                if (error.code === '23514' || error.code === '22007') {
                    return res.status(400).json({ success: false, message: 'The requested date, time or message is invalid.' });
                }
                console.error('Create booking failed:', error.message);
                return res.status(500).json({ success: false, message: 'Could not create booking request.' });
            } finally {
                client?.release();
            }
        },

        async list(req, res) {
            const userId = Number(req.auth.sub);
            let result;
            try {
                if (req.auth.role === 'student') {
                    result = await pool.query(
                        `SELECT b.id, b.student_user_id, b.tutor_id, b.subject, b.requested_date,
                                b.requested_time, b.message, b.status, b.tutor_response,
                                b.created_at, b.updated_at, s.full_name AS student_name,
                                t.name AS tutor_name, t.location, t.monthly_fee,
                                t.profile_image_key, t.profile_image_url
                         FROM bookings b JOIN users s ON s.id = b.student_user_id
                         JOIN tutors t ON t.id = b.tutor_id
                         WHERE b.student_user_id = $1 ORDER BY b.created_at DESC`, [userId]
                    );
                } else if (req.auth.role === 'tutor') {
                    result = await pool.query(
                        `SELECT b.id, b.student_user_id, b.tutor_id, b.subject, b.requested_date,
                                b.requested_time, b.message, b.status, b.tutor_response,
                                b.created_at, b.updated_at, s.full_name AS student_name,
                                t.name AS tutor_name, t.location, t.monthly_fee,
                                t.profile_image_key, t.profile_image_url
                         FROM bookings b JOIN users s ON s.id = b.student_user_id
                         JOIN tutors t ON t.id = b.tutor_id
                         WHERE t.user_id = $1 ORDER BY b.created_at DESC`, [userId]
                    );
                } else {
                    return res.status(403).json({ success: false, message: 'This account cannot access bookings.' });
                }
                return res.json({ success: true, bookings: result.rows });
            } catch (error) {
                console.error('List bookings failed:', error.message);
                return res.status(500).json({ success: false, message: 'Could not load bookings.' });
            }
        },

        async respond(req, res) {
            const userId = Number(req.auth.sub);
            if (req.auth.role !== 'tutor') {
                return res.status(403).json({ success: false, message: 'Only tutors can respond to booking requests.' });
            }
            const id = parseId(req.params.id);
            const { status, tutor_response: response } = req.body ?? {};
            if (!id || !['accepted', 'rejected'].includes(status)) {
                return res.status(400).json({ success: false, message: 'Status must be accepted or rejected.' });
            }
            if (response != null && (typeof response !== 'string' || response.trim().length > 500)) {
                return res.status(400).json({ success: false, message: 'The response must be 500 characters or fewer.' });
            }
            let client;
            let transactionOpen = false;
            try {
                client = await pool.connect();
                await client.query('BEGIN');
                transactionOpen = true;
                const updated = await client.query(
                    `UPDATE bookings b SET status = $1, tutor_response = $2, updated_at = NOW()
                     FROM tutors t
                     WHERE b.id = $3 AND b.tutor_id = t.id AND t.user_id = $4
                       AND b.status = 'pending'
                     RETURNING b.id, b.student_user_id, b.subject, b.tutor_id`,
                    [status, response?.trim() || null, id, userId]
                );
                if (!updated.rows.length) {
                    const exists = await client.query(
                        `SELECT b.status, t.user_id FROM bookings b JOIN tutors t ON t.id = b.tutor_id WHERE b.id = $1`, [id]
                    );
                    await client.query('ROLLBACK');
                    transactionOpen = false;
                    if (!exists.rows.length) return res.status(404).json({ success: false, message: 'Booking not found.' });
                    if (Number(exists.rows[0].user_id) !== userId) return res.status(403).json({ success: false, message: 'You cannot respond to this booking.' });
                    return res.status(409).json({ success: false, message: 'Only pending bookings can be answered.' });
                }
                const changed = updated.rows[0];
                const notification = await insertNotification(client, {
                    recipientUserId: changed.student_user_id,
                    type: status === 'accepted' ? 'booking_accepted' : 'booking_rejected',
                    title: status === 'accepted' ? 'Booking accepted' : 'Booking declined',
                    message: `Your ${changed.subject} booking request was ${status}.`,
                    relatedEntityType: 'booking',
                    relatedEntityId: changed.id,
                    relatedTutorId: changed.tutor_id,
                });
                const booking = await getBooking(client, id);
                await client.query('COMMIT');
                transactionOpen = false;
                const io = req.app.get('io');
                try {
                    io?.to(`user:${Number(changed.student_user_id)}`).emit('booking:responded', { bookingId: Number(id), status });
                } catch (broadcastError) {
                    console.error('Booking response broadcast failed:', broadcastError.message);
                }
                try {
                    emitNotification(io, notification);
                } catch (broadcastError) {
                    console.error('Booking notification broadcast failed:', broadcastError.message);
                }
                return res.json({ success: true, booking });
            } catch (error) {
                if (client && transactionOpen) {
                    try {
                        await client.query('ROLLBACK');
                    } catch (rollbackError) {
                        console.error('Booking response rollback failed:', rollbackError.message);
                    }
                }
                console.error('Respond to booking failed:', error.message);
                return res.status(500).json({ success: false, message: 'Could not update booking.' });
            } finally {
                client?.release();
            }
        },

        async cancel(req, res) {
            const userId = Number(req.auth.sub);
            const id = parseId(req.params.id);
            if (!id) return res.status(400).json({ success: false, message: 'Invalid booking ID.' });
            if (req.auth.role !== 'student') return res.status(403).json({ success: false, message: 'Only the requesting student can cancel this booking.' });
            let client;
            let transactionOpen = false;
            try {
                client = await pool.connect();
                await client.query('BEGIN');
                transactionOpen = true;
                const updated = await client.query(
                    `UPDATE bookings SET status = 'cancelled', updated_at = NOW()
                     WHERE id = $1 AND student_user_id = $2 AND status = 'pending'
                     RETURNING id, tutor_id, subject`, [id, userId]
                );
                if (!updated.rows.length) {
                    const exists = await client.query('SELECT student_user_id, status FROM bookings WHERE id = $1', [id]);
                    await client.query('ROLLBACK');
                    transactionOpen = false;
                    if (!exists.rows.length) return res.status(404).json({ success: false, message: 'Booking not found.' });
                    if (Number(exists.rows[0].student_user_id) !== userId) return res.status(403).json({ success: false, message: 'You cannot cancel this booking.' });
                    return res.status(409).json({ success: false, message: 'Only pending bookings can be cancelled.' });
                }
                const changed = updated.rows[0];
                const recipient = await client.query(
                    `SELECT u.id
                     FROM tutors t
                     JOIN users u ON u.id = t.user_id AND u.role = 'tutor'
                     WHERE t.id = $1 AND t.user_id IS NOT NULL`,
                    [changed.tutor_id]
                );
                const notification = recipient.rows.length
                    ? await insertNotification(client, {
                        recipientUserId: recipient.rows[0].id,
                        type: 'booking_cancelled',
                        title: 'Booking cancelled',
                        message: `A ${changed.subject} booking request was cancelled.`,
                        relatedEntityType: 'booking',
                        relatedEntityId: changed.id,
                        relatedTutorId: changed.tutor_id,
                    })
                    : null;
                const booking = await getBooking(client, id);
                await client.query('COMMIT');
                transactionOpen = false;
                try {
                    emitNotification(req.app.get('io'), notification);
                } catch (broadcastError) {
                    console.error('Booking cancellation notification broadcast failed:', broadcastError.message);
                }
                return res.json({ success: true, booking });
            } catch (error) {
                if (client && transactionOpen) {
                    try {
                        await client.query('ROLLBACK');
                    } catch (rollbackError) {
                        console.error('Booking cancellation rollback failed:', rollbackError.message);
                    }
                }
                console.error('Cancel booking failed:', error.message);
                return res.status(500).json({ success: false, message: 'Could not cancel booking.' });
            } finally {
                client?.release();
            }
        },
    };
}

function unownedTutorResponse(res) {
    return res.status(409).json({
        success: false,
        code: 'TUTOR_PROFILE_UNOWNED',
        message: 'Booking is temporarily unavailable because this tutor profile is not linked to a tutor account.',
    });
}

function validDate(value) {
    const [year, month, day] = value.split('-').map(Number);
    const date = new Date(Date.UTC(year, month - 1, day));
    return date.getUTCFullYear() === year && date.getUTCMonth() === month - 1 && date.getUTCDate() === day
        && date > new Date(new Date().toISOString().slice(0, 10));
}

function parseId(value) {
    if (!/^[1-9]\d*$/.test(String(value))) return null;
    const id = Number(value);
    return Number.isSafeInteger(id) ? id : null;
}

module.exports = { createBookingHandlers };
