
const crypto = require('crypto');
const { createServer } = require('http');
const express = require('express');
require('dotenv').config();

const pool = require('./db');
const bcrypt = require('bcryptjs');
const jwt = require('jsonwebtoken');
const nodemailer = require('nodemailer');

const app = express();
const PORT = process.env.PORT || 3000;

if (!process.env.JWT_SECRET || process.env.JWT_SECRET.length < 32) {
    console.error(
        'Startup failed: JWT_SECRET must be configured with at least 32 characters.'
    );
    process.exit(1);
}

const { Server: SocketIOServer } = require('socket.io');
const { attachRealtimeHandlers } = require('./realtime');

app.use(express.json());

/**
 * JWT authentication middleware
 * Protects routes that explicitly use requireAuth.
 */
function requireAuth(req, res, next) {
    const authHeader = req.headers.authorization;

    if (
        typeof authHeader !== 'string' ||
        !authHeader.startsWith('Bearer ')
    ) {
        return res.status(401).json({
            success: false,
            message: 'Authentication token is required',
        });
    }

    const token = authHeader.slice(7).trim();

    if (!token) {
        return res.status(401).json({
            success: false,
            message: 'Authentication token is required',
        });
    }

    if (!process.env.JWT_SECRET) {
        console.error('JWT_SECRET is not configured');

        return res.status(500).json({
            success: false,
            message: 'Authentication service is not configured',
        });
    }

    try {
        const decoded = jwt.verify(
            token,
            process.env.JWT_SECRET,
            {
                issuer: 'smarttutor-api',
                audience: 'smarttutor-app',
            }
        );

        if (
            typeof decoded === 'string' ||
            !decoded.sub ||
            !Number.isInteger(Number(decoded.sub)) ||
            Number(decoded.sub) < 1
        ) {
            return res.status(401).json({
                success: false,
                message: 'Invalid authentication token',
            });
        }

        req.auth = decoded;
        next();
    } catch (error) {
        return res.status(401).json({
            success: false,
            message: error.name === 'TokenExpiredError'
                ? 'Authentication token has expired'
                : 'Invalid authentication token',
        });
    }
}


// Basic route
app.get('/', (req, res) => {
    res.json({
        message: 'Welcome to SmartTutor Backend!',
        status: 'running',
    });
});

// Health check
app.get('/api/health', async (req, res) => {
    try {
        const result = await pool.query(
            'SELECT current_database() AS database'
        );

        res.status(200).json({
            success: true,
            message: 'SmartTutor API and database are working!',
            database: result.rows[0].database,
            timestamp: new Date().toISOString(),
        });
    } catch (error) {
        console.error('Database health check failed:', error.message);

        res.status(500).json({
            success: false,
            message: 'Database connection failed',
        });
    }
});


app.get('/api/tutors', async (req, res) => {
    try {
        const {
            class_level,
            subject,
            location,
            min_fee,
            max_fee,
            min_rating,
            sort = 'rating_desc',
            mode: requestedMode,
            page = '1',
            limit = '10',
        } = req.query;

        let classLevel;
        if (class_level !== undefined) {
            if (typeof class_level !== 'string') {
                return res.status(400).json({
                    success: false,
                    message:
                        'class_level must be a non-empty string of at most 30 characters',
                });
            }

            classLevel = class_level.trim();
            if (!classLevel || Array.from(classLevel).length > 30) {
                return res.status(400).json({
                    success: false,
                    message:
                        'class_level must be a non-empty string of at most 30 characters',
                });
            }
        }

        const sortOrders = new Map([
            ['rating_desc', 't.rating DESC, t.id ASC'],
            ['fee_asc', 't.monthly_fee ASC, t.id ASC'],
            ['fee_desc', 't.monthly_fee DESC, t.id ASC'],
        ]);
        const orderBy =
            typeof sort === 'string' ? sortOrders.get(sort) : undefined;

        if (!orderBy) {
            return res.status(400).json({
                success: false,
                message: 'sort must be rating_desc, fee_asc, or fee_desc',
            });
        }

        const modeValuesByFilter = new Map([
            ['online', ['online', 'both']],
            ['offline', ['home', 'offline', 'both']],
            ['both', ['online', 'home', 'offline', 'both']],
        ]);
        const mode =
            typeof requestedMode === 'string'
                ? requestedMode.trim().toLowerCase()
                : undefined;
        const modeValues =
            mode === undefined ? undefined : modeValuesByFilter.get(mode);

        if (requestedMode !== undefined && !modeValues) {
            return res.status(400).json({
                success: false,
                message: 'mode must be online, offline, or both',
            });
        }

        const parseFee = (value) => {
            if (value === undefined) {
                return undefined;
            }

            if (
                typeof value !== 'string' ||
                !/^-?(?:\d+(?:\.\d*)?|\.\d+)$/.test(value.trim())
            ) {
                return NaN;
            }

            const fee = Number(value);
            return Number.isFinite(fee) && fee >= 0 ? fee : NaN;
        };

        const minFee = parseFee(min_fee);
        const maxFee = parseFee(max_fee);
        const minRating = (() => {
            if (min_rating === undefined) {
                return undefined;
            }

            if (
                typeof min_rating !== 'string' ||
                !/^(?:\d+(?:\.\d*)?|\.\d+)$/.test(min_rating.trim())
            ) {
                return NaN;
            }

            const rating = Number(min_rating);
            return Number.isFinite(rating) && rating <= 5 ? rating : NaN;
        })();

        if (min_fee !== undefined && !Number.isFinite(minFee)) {
            return res.status(400).json({
                success: false,
                message: 'min_fee must be a non-negative number',
            });
        }

        if (max_fee !== undefined && !Number.isFinite(maxFee)) {
            return res.status(400).json({
                success: false,
                message: 'max_fee must be a non-negative number',
            });
        }

        if (min_rating !== undefined && !Number.isFinite(minRating)) {
            return res.status(400).json({
                success: false,
                message: 'min_rating must be a number between 0 and 5',
            });
        }

        if (
            minFee !== undefined &&
            maxFee !== undefined &&
            minFee > maxFee
        ) {
            return res.status(400).json({
                success: false,
                message: 'min_fee must not be greater than max_fee',
            });
        }

        const pageNumber = Number(page);
        const pageSize = Number(limit);

        if (
            !Number.isInteger(pageNumber) ||
            !Number.isInteger(pageSize) ||
            pageNumber < 1 ||
            pageSize < 1 ||
            pageSize > 50
        ) {
            return res.status(400).json({
                success: false,
                message: 'page must be positive; limit must be between 1 and 50',
            });
        }

        const conditions = ['t.is_available = TRUE'];
        const values = [];

        if (classLevel !== undefined) {
            values.push(classLevel);
            conditions.push(`t.class_level = $${values.length}`);
        }

        if (subject) {
            values.push(subject);
            conditions.push(`t.subject ILIKE $${values.length}`);
        }

        if (location) {
            values.push(location);
            conditions.push(`t.location ILIKE $${values.length}`);
        }

        if (minFee !== undefined) {
            values.push(minFee);
            conditions.push(`t.monthly_fee >= $${values.length}`);
        }

        if (maxFee !== undefined) {
            values.push(maxFee);
            conditions.push(`t.monthly_fee <= $${values.length}`);
        }

        if (minRating !== undefined && minRating > 0) {
            values.push(minRating);
            conditions.push(`t.rating >= $${values.length}`);
        }

        if (modeValues) {
            values.push(modeValues);
            conditions.push(
                `LOWER(TRIM(u.teaching_mode)) = ANY($${values.length}::text[])`
            );
        }

        const whereClause = conditions.join(' AND ');

        const countResult = await pool.query(
            `SELECT COUNT(*)::int AS total
       FROM tutors t
       LEFT JOIN users u ON u.id = t.user_id
       WHERE ${whereClause}`,
            values
        );

        const total = countResult.rows[0].total;
        const offset = (pageNumber - 1) * pageSize;

        const queryValues = [...values, pageSize, offset];


        const result = await pool.query(
            `SELECT
    t.id,
    t.name,
    t.subject,
    t.class_level,
    t.location,
    t.monthly_fee,
    t.rating,
    t.is_available,
    t.education,
    t.experience_years,
    t.intro_video_url,
    t.latitude,
    t.longitude,
    u.teaching_mode,
    (
        SELECT COUNT(*)::int
        FROM tutor_ratings tr
        WHERE tr.tutor_id = t.id
    ) AS review_count
 FROM tutors t
 LEFT JOIN users u ON u.id = t.user_id
 WHERE ${whereClause}
 ORDER BY ${orderBy}
 LIMIT $${values.length + 1}
 OFFSET $${values.length + 2}`,
            queryValues
        );


        res.json({
            success: true,
            filters: {
                class_level: classLevel ?? null,
                subject: subject || null,
                location: location || null,
                min_fee: minFee === undefined ? null : minFee,
                max_fee: maxFee === undefined ? null : maxFee,
                min_rating: minRating === undefined ? null : minRating,
                sort,
                mode: mode ?? null,
            },
            pagination: {
                page: pageNumber,
                limit: pageSize,
                total,
                totalPages: Math.ceil(total / pageSize),
            },
            tutors: result.rows,
        });
    } catch (error) {
        console.error('Tutor search failed:', error.message);

        res.status(500).json({
            success: false,
            message: 'Failed to search tutors',
        });
    }
});


/* =========================
   TUTOR MY PROFILE API
========================= */

// Create a tutor profile for the authenticated tutor.
app.post('/api/tutors/me', requireAuth, async (req, res) => {
    try {
        const userId = Number(req.auth.sub);

        if (req.auth.role !== 'tutor') {
            return res.status(403).json({
                success: false,
                message: 'Only tutor accounts can create tutor profiles',
            });
        }

        const {
            subject,
            class_level,
            monthly_fee,
            education,
            experience_years,
            latitude,
            longitude,
        } = req.body;

        if (
            typeof subject !== 'string' ||
            typeof class_level !== 'string' ||
            typeof monthly_fee !== 'number' ||
            !Number.isFinite(monthly_fee) ||
            monthly_fee < 0 ||
            !Number.isInteger(monthly_fee)
        ) {
            return res.status(400).json({
                success: false,
                message: 'Valid subject, class_level and monthly_fee are required',
            });
        }

        if (
            education != null &&
            (typeof education !== 'string' || education.trim().length > 150)
        ) {
            return res.status(400).json({
                success: false,
                message: 'Education must be a string of up to 150 characters',
            });
        }

        if (
            experience_years != null &&
            (!Number.isInteger(experience_years) ||
                experience_years < 0 ||
                experience_years > 60)
        ) {
            return res.status(400).json({
                success: false,
                message: 'Experience years must be between 0 and 60',
            });
        }

        const hasLatitude = latitude != null;
        const hasLongitude = longitude != null;

        if (
            hasLatitude !== hasLongitude ||
            (hasLatitude &&
                (typeof latitude !== 'number' ||
                    !Number.isFinite(latitude) ||
                    latitude < -90 ||
                    latitude > 90)) ||
            (hasLongitude &&
                (typeof longitude !== 'number' ||
                    !Number.isFinite(longitude) ||
                    longitude < -180 ||
                    longitude > 180))
        ) {
            return res.status(400).json({
                success: false,
                message: 'Valid latitude and longitude must be provided together',
            });
        }

        const profileData = await pool.query(
            `SELECT full_name, area
             FROM users
             WHERE id = $1 AND role = 'tutor'`,
            [userId]
        );

        if (profileData.rows.length === 0) {
            return res.status(404).json({
                success: false,
                message: 'Tutor account not found',
            });
        }

        const { full_name, area } = profileData.rows[0];

        const result = await pool.query(
            `INSERT INTO tutors
    (user_id, name, subject, class_level, location,
     monthly_fee, education, experience_years, latitude, longitude)
 VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
 RETURNING id, user_id, name, subject, class_level,
           location, monthly_fee, rating, is_available,
           education, experience_years, intro_video_url,
           latitude, longitude`,
            [
                userId,
                full_name,
                subject.trim(),
                class_level.trim(),
                area,
                monthly_fee,
                education?.trim() || null,
                experience_years ?? null,
                latitude ?? null,
                longitude ?? null,
            ]
        );

        return res.status(201).json({
            success: true,
            message: 'Tutor profile created successfully',
            tutor: result.rows[0],
        });
    } catch (error) {
        if (error.code === '23505') {
            return res.status(409).json({
                success: false,
                message: 'You already have a tutor profile',
            });
        }

        console.error('Tutor profile creation failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Failed to create tutor profile',
        });
    }
});


// Get the authenticated tutor's own profile.
app.get('/api/tutors/me', requireAuth, async (req, res) => {
    try {
        if (req.auth.role !== 'tutor') {
            return res.status(403).json({
                success: false,
                message: 'Only tutor accounts can access this profile',
            });
        }

        const userId = Number(req.auth.sub);

        const result = await pool.query(
            `SELECT
                id,
                user_id,
                name,
                subject,
                class_level,
                location,
                monthly_fee,
                rating,
                is_available,
                education,
                experience_years,
                intro_video_url,
                latitude,
                longitude,
                (
                    SELECT COUNT(*)::int
                    FROM tutor_ratings tr
                    WHERE tr.tutor_id = tutors.id
                ) AS review_count
             FROM tutors
             WHERE user_id = $1
             LIMIT 1`,
            [userId]
        );

        if (result.rows.length === 0) {
            return res.status(404).json({
                success: false,
                message: 'Tutor profile has not been created yet',
            });
        }

        return res.status(200).json({
            success: true,
            tutor: result.rows[0],
        });
    } catch (error) {
        console.error('My tutor profile fetch failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Failed to fetch tutor profile',
        });
    }
});


/* =========================
   UPDATE TUTOR INTRO VIDEO
========================= */

app.put('/api/tutors/me/intro-video', requireAuth, async (req, res) => {
    try {
        if (req.auth.role !== 'tutor') {
            return res.status(403).json({
                success: false,
                message: 'Only tutors can update intro videos',
            });
        }

        const userId = Number(req.auth.sub);
        const { intro_video_url } = req.body;

        if (
            intro_video_url !== null &&
            typeof intro_video_url !== 'string'
        ) {
            return res.status(400).json({
                success: false,
                message: 'intro_video_url must be a string or null',
            });
        }

        const videoUrl = intro_video_url?.trim() || null;

        if (videoUrl !== null) {
            if (videoUrl.length > 500) {
                return res.status(400).json({
                    success: false,
                    message: 'Video URL must not exceed 500 characters',
                });
            }

            let parsedUrl;

            try {
                parsedUrl = new URL(videoUrl);
            } catch {
                return res.status(400).json({
                    success: false,
                    message: 'Please provide a valid YouTube URL',
                });
            }

            const allowedHosts = [
                'youtube.com',
                'www.youtube.com',
                'm.youtube.com',
                'youtu.be',
                'www.youtube-nocookie.com',
            ];

            if (
                !['http:', 'https:'].includes(parsedUrl.protocol) ||
                !allowedHosts.includes(parsedUrl.hostname)
            ) {
                return res.status(400).json({
                    success: false,
                    message: 'Only YouTube video URLs are allowed',
                });
            }

            const videoId = parsedUrl.hostname === 'youtu.be'
                ? parsedUrl.pathname.split('/').filter(Boolean)[0]
                : parsedUrl.searchParams.get('v') ||
                parsedUrl.pathname.split('/').filter(Boolean).pop();

            if (!videoId || !/^[a-zA-Z0-9_-]{11}$/.test(videoId)) {
                return res.status(400).json({
                    success: false,
                    message: 'Invalid YouTube video URL',
                });
            }
        }

        const result = await pool.query(
            `UPDATE tutors
             SET intro_video_url = $1
             WHERE user_id = $2
             RETURNING id, intro_video_url`,
            [videoUrl, userId]
        );

        if (result.rows.length === 0) {
            return res.status(404).json({
                success: false,
                message: 'Please create your tutor profile first',
            });
        }

        return res.status(200).json({
            success: true,
            message: videoUrl
                ? 'Intro video updated successfully'
                : 'Intro video removed successfully',
            tutor: result.rows[0],
        });
    } catch (error) {
        console.error('Intro video update failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Failed to update intro video',
        });
    }
});

/* =========================
   TUTOR LOCATION UPDATE API
========================= */

app.put('/api/tutors/me/location', requireAuth, async (req, res) => {
    try {
        if (req.auth.role !== 'tutor') {
            return res.status(403).json({
                success: false,
                message: 'Only tutors can update their location',
            });
        }

        const userId = Number(req.auth.sub);
        const { latitude, longitude } = req.body;

        // Validate coordinates
        if (
            typeof latitude !== 'number' ||
            !Number.isFinite(latitude) ||
            latitude < -90 ||
            latitude > 90 ||
            typeof longitude !== 'number' ||
            !Number.isFinite(longitude) ||
            longitude < -180 ||
            longitude > 180
        ) {
            return res.status(400).json({
                success: false,
                message: 'Valid latitude and longitude are required',
            });
        }

        // Update tutor coordinates
        const result = await pool.query(
            `UPDATE tutors
             SET latitude = $1,
                 longitude = $2
             WHERE user_id = $3
             RETURNING id, name, latitude, longitude`,
            [latitude, longitude, userId]
        );

        if (result.rows.length === 0) {
            return res.status(404).json({
                success: false,
                message: 'Please create your tutor profile first',
            });
        }

        return res.status(200).json({
            success: true,
            message: 'Tutor location updated successfully',
            tutor: result.rows[0],
        });
    } catch (error) {
        console.error('Tutor location update failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Failed to update tutor location',
        });
    }
});



/* =========================
   TUTOR COMMENTS APIs
========================= */

// Get all comments for a tutor
app.get('/api/tutors/:id/comments', requireAuth, async (req, res) => {
    try {
        const tutorId = Number(req.params.id);
        const userId = Number(req.auth.sub);

        if (!Number.isInteger(tutorId) || tutorId < 1) {
            return res.status(400).json({
                success: false,
                message: 'Invalid tutor ID',
            });
        }

        const result = await pool.query(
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
             WHERE c.tutor_id = $1
             GROUP BY c.id, u.full_name, mine.reaction_type
             ORDER BY c.created_at DESC`,
            [tutorId, userId]
        );

        return res.json({
            success: true,
            comments: result.rows,
        });
    } catch (error) {
        console.error('Get tutor comments failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Failed to load comments',
        });
    }
});


// Add a new comment
app.post('/api/tutors/:id/comments', requireAuth, async (req, res) => {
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

        return res.status(201).json({
            success: true,
            comment: {
                ...comment,
                author: user.rows[0].full_name,
                likes: 0,
                dislikes: 0,
                mine: null,
            },
        });
    } catch (error) {
        console.error('Add tutor comment failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Failed to add comment',
        });
    }
});


/* =========================
   COMMENT REACTION API
========================= */

// Add, change or remove a like/dislike
app.post('/api/comments/:id/reaction', requireAuth, async (req, res) => {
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

        // Lock the comment to prevent simultaneous reaction conflicts.
        const commentResult = await client.query(
            `SELECT id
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

        // Check the user's existing reaction.
        const existing = await client.query(
            `SELECT reaction_type
             FROM comment_reactions
             WHERE comment_id = $1 AND user_id = $2`,
            [commentId, userId]
        );

        if (existing.rows.length > 0 &&
            existing.rows[0].reaction_type === reaction) {

            // Clicking the same reaction again removes it.
            await client.query(
                `DELETE FROM comment_reactions
                 WHERE comment_id = $1 AND user_id = $2`,
                [commentId, userId]
            );

        } else {
            // Insert a new reaction or update the existing one.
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

        // Return the updated comment and reaction counts.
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

        await client.query('COMMIT');

        return res.json({
            success: true,
            comment: result.rows[0],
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
});

/* =========================
   TUTOR RATING APIs
========================= */

// Get tutor's average rating, total ratings and current user's rating.
app.get('/api/tutors/:id/rating', requireAuth, async (req, res) => {
    try {
        const tutorId = Number(req.params.id);
        const userId = req.auth.sub;

        if (!Number.isSafeInteger(tutorId) || tutorId < 1) {
            return res.status(400).json({
                success: false,
                message: 'Invalid tutor ID',
            });
        }

        const result = await pool.query(
            `SELECT
                t.id AS "tutorId",
                COALESCE(stats.average_rating, 0)::float8
                    AS "averageRating",
                COALESCE(stats.total_ratings, 0)::int
    AS "totalRatings",

COALESCE(
    (
        SELECT jsonb_object_agg(rating, rating_count)
        FROM (
            SELECT
                rating,
                COUNT(*)::int AS rating_count
            FROM tutor_ratings
            WHERE tutor_id = t.id
            GROUP BY rating
        ) breakdown
    ),
    '{}'::jsonb
) AS "ratingBreakdown",

mine.rating AS "myRating"
             FROM tutors t
             LEFT JOIN (
                SELECT
                    tutor_id,
                    ROUND(AVG(rating)::numeric, 2)::float8
                        AS average_rating,
                    COUNT(*)::int AS total_ratings
                FROM tutor_ratings
                WHERE tutor_id = $1
                GROUP BY tutor_id
             ) stats ON stats.tutor_id = t.id
             LEFT JOIN tutor_ratings mine
                ON mine.tutor_id = t.id
                AND mine.user_id = $2
             WHERE t.id = $1`,
            [tutorId, userId]
        );

        if (result.rows.length === 0) {
            return res.status(404).json({
                success: false,
                message: 'Tutor not found',
            });
        }

        return res.json({
            success: true,
            rating: result.rows[0],
        });

    } catch (error) {
        console.error('Get tutor rating failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Failed to load tutor rating',
        });
    }
});


// Submit or update the current user's tutor rating.
app.post('/api/tutors/:id/rating', requireAuth, async (req, res) => {
    const tutorId = Number(req.params.id);
    const userId = req.auth.sub;
    const stars = req.body.rating;

    if (!Number.isSafeInteger(tutorId) || tutorId < 1) {
        return res.status(400).json({
            success: false,
            message: 'Invalid tutor ID',
        });
    }

    if (!Number.isInteger(stars) || stars < 1 || stars > 5) {
        return res.status(400).json({
            success: false,
            message: 'Rating must be an integer between 1 and 5',
        });
    }

    let client;

    try {
        client = await pool.connect();
        await client.query('BEGIN');

        // Lock the tutor row to serialize rating updates.
        const tutor = await client.query(
            `SELECT id
             FROM tutors
             WHERE id = $1
             FOR UPDATE`,
            [tutorId]
        );

        if (tutor.rows.length === 0) {
            await client.query('ROLLBACK');

            return res.status(404).json({
                success: false,
                message: 'Tutor not found',
            });
        }

        // One rating per user per tutor.
        await client.query(
            `INSERT INTO tutor_ratings
                (tutor_id, user_id, rating)
             VALUES ($1, $2, $3)
             ON CONFLICT (tutor_id, user_id)
             DO UPDATE SET
                rating = EXCLUDED.rating,
                updated_at = NOW()`,
            [tutorId, userId, stars]
        );

        // Recalculate average and total ratings.
        const stats = await client.query(
            `SELECT
                ROUND(AVG(rating)::numeric, 2)::float8
                    AS "averageRating",
                COUNT(*)::int AS "totalRatings"
             FROM tutor_ratings
             WHERE tutor_id = $1`,
            [tutorId]
        );

        const averageRating = stats.rows[0].averageRating;
        const totalRatings = stats.rows[0].totalRatings;

        // Keep the existing tutors.rating column synchronized.
        await client.query(
            `UPDATE tutors
             SET rating = $1
             WHERE id = $2`,
            [averageRating, tutorId]
        );

        await client.query('COMMIT');

        return res.json({
            success: true,
            message: 'Rating submitted successfully',
            rating: {
                tutorId,
                averageRating,
                totalRatings,
                myRating: stars,
            },
        });

    } catch (error) {
        if (client) {
            await client.query('ROLLBACK').catch(() => { });
        }

        console.error('Submit tutor rating failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Failed to submit tutor rating',
        });

    } finally {
        if (client) {
            client.release();
        }
    }
});


/* =========================
   AUTHENTICATION APIs
========================= */

const emailOtpTransporter = nodemailer.createTransport({
    host: process.env.SMTP_HOST,
    port: Number(process.env.SMTP_PORT || 465),
    secure: Number(process.env.SMTP_PORT || 465) === 465,
    auth: {
        user: process.env.SMTP_USER,
        pass: process.env.SMTP_PASS,
    },
});

function normalizeEmailOtpHash(email, code) {
    return crypto
        .createHmac('sha256', process.env.JWT_SECRET)
        .update(`${email}:${code}`)
        .digest('hex');
}

// Request a registration email OTP
app.post('/api/auth/request-email-otp', async (req, res) => {
    try {
        const email = typeof req.body.email === 'string'
            ? req.body.email.trim().toLowerCase()
            : '';

        if (
            email.length > 255 ||
            !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)
        ) {
            return res.status(400).json({
                success: false,
                message: 'Please provide a valid email address.',
            });
        }

        // Basic per-email rate limits: 1 request/minute, 5/hour.
        const recent = await pool.query(
            `SELECT
                COUNT(*) FILTER (
                    WHERE created_at > NOW() - INTERVAL '1 hour'
                )::int AS hourly_count,
                MAX(created_at) AS last_sent
             FROM email_otp_codes
             WHERE LOWER(email) = LOWER($1)
               AND created_at > NOW() - INTERVAL '1 hour'`,
            [email]
        );

        const stats = recent.rows[0];

        if (
            stats.hourly_count >= 5 ||
            (stats.last_sent &&
                Date.now() - new Date(stats.last_sent).getTime() < 60000)
        ) {
            return res.status(429).json({
                success: false,
                message: 'Please wait before requesting another code.',
            });
        }

        // Do not issue registration OTPs to existing accounts.
        const existing = await pool.query(
            'SELECT 1 FROM users WHERE LOWER(email) = LOWER($1) LIMIT 1',
            [email]
        );

        if (existing.rows.length > 0) {
            return res.status(409).json({
                success: false,
                message: 'This email is already registered.',
            });
        }

        const code = String(crypto.randomInt(0, 1000000))
            .padStart(6, '0');

        const codeHash = normalizeEmailOtpHash(email, code);

        // Invalidate older codes before creating a fresh one.
        await pool.query(
            `DELETE FROM email_otp_codes
             WHERE LOWER(email) = LOWER($1)`,
            [email]
        );

        await pool.query(
            `INSERT INTO email_otp_codes
                (email, code_hash, expires_at, attempts)
             VALUES ($1, $2, NOW() + INTERVAL '5 minutes', 0)`,
            [email, codeHash]
        );

        try {
            await emailOtpTransporter.sendMail({
                from: process.env.SMTP_USER,
                to: email,
                subject: 'SmartTutor email verification code',
                text: `Your SmartTutor verification code is ${code}. It expires in 5 minutes. Do not share this code with anyone.`,
            });
        } catch (mailError) {
            // Do not leave a usable code when sending fails.
            await pool.query(
                `DELETE FROM email_otp_codes
                 WHERE LOWER(email) = LOWER($1)
                   AND code_hash = $2`,
                [email, codeHash]
            );
            throw mailError;
        }

        return res.json({
            success: true,
            message: 'If the email can be used, a verification code has been sent.',
        });
    } catch (error) {
        console.error('Email OTP request failed:', error.message);
        return res.status(500).json({
            success: false,
            message: 'Could not send the verification code.',
        });
    }
});

// Verify registration email OTP
app.post('/api/auth/verify-email-otp', async (req, res) => {
    try {
        const email = typeof req.body.email === 'string'
            ? req.body.email.trim().toLowerCase()
            : '';
        const code = typeof req.body.code === 'string'
            ? req.body.code.trim()
            : '';

        if (
            !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) ||
            !/^\d{6}$/.test(code)
        ) {
            return res.status(400).json({
                success: false,
                message: 'A valid email and 6-digit code are required.',
            });
        }

        const result = await pool.query(
            `SELECT id, code_hash, attempts
             FROM email_otp_codes
             WHERE LOWER(email) = LOWER($1)
               AND expires_at > NOW()
               AND consumed_at IS NULL
               AND verified_at IS NULL
               AND attempts < 5
             ORDER BY created_at DESC
             LIMIT 1`,
            [email]
        );

        if (result.rows.length === 0) {
            return res.status(400).json({
                success: false,
                message: 'The code is invalid, expired, or has reached its attempt limit.',
            });
        }

        const otpRow = result.rows[0];
        const submittedHash = normalizeEmailOtpHash(email, code);

        const expected = Buffer.from(otpRow.code_hash, 'hex');
        const submitted = Buffer.from(submittedHash, 'hex');

        const matches =
            expected.length === submitted.length &&
            crypto.timingSafeEqual(expected, submitted);

        if (!matches) {
            await pool.query(
                `UPDATE email_otp_codes
                 SET attempts = attempts + 1
                 WHERE id = $1
                   AND verified_at IS NULL
                   AND consumed_at IS NULL`,
                [otpRow.id]
            );

            return res.status(400).json({
                success: false,
                message: 'Incorrect verification code.',
            });
        }

        await pool.query(
            `UPDATE email_otp_codes
             SET verified_at = NOW()
             WHERE id = $1
               AND verified_at IS NULL
               AND consumed_at IS NULL`,
            [otpRow.id]
        );

        return res.json({
            success: true,
            message: 'Email verified. You can now complete registration.',
        });
    } catch (error) {
        console.error('Email OTP verification failed:', error.message);
        return res.status(500).json({
            success: false,
            message: 'Could not verify the code.',
        });
    }
});


/* =========================
   PASSWORD RESET APIs
========================= */

// 1. Request password reset OTP
app.post('/api/auth/forgot-password', async (req, res) => {
    try {
        const email = typeof req.body.email === 'string'
            ? req.body.email.trim().toLowerCase()
            : '';

        if (
            email.length > 255 ||
            !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)
        ) {
            return res.status(400).json({
                success: false,
                message: 'Please provide a valid email address.',
            });
        }

        // Rate limit: maximum 5 requests per hour,
        // with at least 60 seconds between requests.
        const recent = await pool.query(
            `SELECT
                COUNT(*) FILTER (
                    WHERE created_at > NOW() - INTERVAL '1 hour'
                )::int AS hourly_count,
                MAX(created_at) AS last_sent
             FROM password_reset_otps
             WHERE LOWER(email) = LOWER($1)
               AND created_at > NOW() - INTERVAL '1 hour'`,
            [email]
        );

        const stats = recent.rows[0];

        if (
            stats.hourly_count >= 5 ||
            (stats.last_sent &&
                Date.now() - new Date(stats.last_sent).getTime() < 60000)
        ) {
            return res.status(429).json({
                success: false,
                message: 'Please wait before requesting another code.',
            });
        }

        const existing = await pool.query(
            `SELECT id
             FROM users
             WHERE LOWER(email) = LOWER($1)
             LIMIT 1`,
            [email]
        );

        // Do not reveal whether an account exists.
        if (existing.rows.length === 0) {
            return res.json({
                success: true,
                message: 'If an account exists, a reset code has been sent.',
            });
        }

        const code = String(crypto.randomInt(0, 1000000))
            .padStart(6, '0');

        const codeHash = normalizeEmailOtpHash(email, code);

        // Invalidate previous unused reset codes.
        await pool.query(
            `UPDATE password_reset_otps
             SET consumed_at = NOW()
             WHERE LOWER(email) = LOWER($1)
               AND consumed_at IS NULL`,
            [email]
        );

        await pool.query(
            `INSERT INTO password_reset_otps
                (email, code_hash, expires_at, attempts)
             VALUES ($1, $2, NOW() + INTERVAL '5 minutes', 0)`,
            [email, codeHash]
        );

        try {
            await emailOtpTransporter.sendMail({
                from: process.env.SMTP_USER,
                to: email,
                subject: 'SmartTutor Password Reset Code',
                text: `Your SmartTutor password reset code is ${code}. It expires in 5 minutes. Do not share this code with anyone.`,
            });
        } catch (mailError) {
            await pool.query(
                `UPDATE password_reset_otps
                 SET consumed_at = NOW()
                 WHERE LOWER(email) = LOWER($1)
                   AND code_hash = $2
                   AND consumed_at IS NULL`,
                [email, codeHash]
            );

            throw mailError;
        }

        return res.json({
            success: true,
            message: 'If an account exists, a reset code has been sent.',
        });

    } catch (error) {
        console.error('Password reset OTP request failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Could not process the password reset request.',
        });
    }
});


// 2. Verify password reset OTP
app.post('/api/auth/verify-reset-otp', async (req, res) => {
    try {
        const email = typeof req.body.email === 'string'
            ? req.body.email.trim().toLowerCase()
            : '';

        const code = typeof req.body.code === 'string'
            ? req.body.code.trim()
            : '';

        if (
            !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) ||
            !/^\d{6}$/.test(code)
        ) {
            return res.status(400).json({
                success: false,
                message: 'A valid email and 6-digit code are required.',
            });
        }

        const result = await pool.query(
            `SELECT id, code_hash
             FROM password_reset_otps
             WHERE LOWER(email) = LOWER($1)
               AND expires_at > NOW()
               AND consumed_at IS NULL
               AND verified_at IS NULL
               AND attempts < 5
             ORDER BY created_at DESC
             LIMIT 1`,
            [email]
        );

        if (result.rows.length === 0) {
            return res.status(400).json({
                success: false,
                message: 'The code is invalid, expired, or has reached its attempt limit.',
            });
        }

        const otpRow = result.rows[0];
        const submittedHash = normalizeEmailOtpHash(email, code);

        const expected = Buffer.from(otpRow.code_hash, 'hex');
        const submitted = Buffer.from(submittedHash, 'hex');

        const matches =
            expected.length === submitted.length &&
            crypto.timingSafeEqual(expected, submitted);

        if (!matches) {
            await pool.query(
                `UPDATE password_reset_otps
                 SET attempts = attempts + 1
                 WHERE id = $1
                   AND verified_at IS NULL
                   AND consumed_at IS NULL`,
                [otpRow.id]
            );

            return res.status(400).json({
                success: false,
                message: 'Incorrect verification code.',
            });
        }

        await pool.query(
            `UPDATE password_reset_otps
             SET verified_at = NOW()
             WHERE id = $1
               AND verified_at IS NULL
               AND consumed_at IS NULL`,
            [otpRow.id]
        );

        return res.json({
            success: true,
            message: 'OTP verified successfully. You can now reset your password.',
        });

    } catch (error) {
        console.error('Password reset OTP verification failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Could not verify the reset code.',
        });
    }
});


// 3. Reset password using verified OTP
app.post('/api/auth/reset-password', async (req, res) => {
    const email = typeof req.body.email === 'string'
        ? req.body.email.trim().toLowerCase()
        : '';

    const code = typeof req.body.code === 'string'
        ? req.body.code.trim()
        : '';

    const password = req.body.password;

    if (
        !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) ||
        !/^\d{6}$/.test(code) ||
        typeof password !== 'string' ||
        password.length < 8 ||
        password.length > 72
    ) {
        return res.status(400).json({
            success: false,
            message: 'Valid email, OTP and password (8-72 characters) are required.',
        });
    }

    let client;

    try {
        client = await pool.connect();
        await client.query('BEGIN');

        const otpResult = await client.query(
            `SELECT id, code_hash
             FROM password_reset_otps
             WHERE LOWER(email) = LOWER($1)
               AND expires_at > NOW()
               AND consumed_at IS NULL
               AND verified_at IS NOT NULL
               AND attempts < 5
             ORDER BY created_at DESC
             LIMIT 1
             FOR UPDATE`,
            [email]
        );

        if (otpResult.rows.length === 0) {
            await client.query('ROLLBACK');

            return res.status(400).json({
                success: false,
                message: 'Please verify a valid reset code first.',
            });
        }

        const otpRow = otpResult.rows[0];
        const submittedHash = normalizeEmailOtpHash(email, code);

        const expected = Buffer.from(otpRow.code_hash, 'hex');
        const submitted = Buffer.from(submittedHash, 'hex');

        const matches =
            expected.length === submitted.length &&
            crypto.timingSafeEqual(expected, submitted);

        if (!matches) {
            await client.query(
                `UPDATE password_reset_otps
                 SET attempts = attempts + 1
                 WHERE id = $1`,
                [otpRow.id]
            );

            await client.query('COMMIT');

            return res.status(400).json({
                success: false,
                message: 'Incorrect verification code.',
            });
        }

        const passwordHash = await bcrypt.hash(password, 12);

        const userResult = await client.query(
            `UPDATE users
             SET password_hash = $1
             WHERE LOWER(email) = LOWER($2)
             RETURNING id`,
            [passwordHash, email]
        );

        if (userResult.rows.length === 0) {
            await client.query('ROLLBACK');

            return res.status(404).json({
                success: false,
                message: 'Account not found.',
            });
        }

        await client.query(
            `UPDATE password_reset_otps
             SET consumed_at = NOW()
             WHERE id = $1`,
            [otpRow.id]
        );

        await client.query('COMMIT');

        return res.json({
            success: true,
            message: 'Password reset successfully. Please log in with your new password.',
        });

    } catch (error) {
        if (client) {
            await client.query('ROLLBACK').catch(() => { });
        }

        console.error('Password reset failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Could not reset the password.',
        });

    } finally {
        if (client) {
            client.release();
        }
    }
});



// Register a new student or tutor
app.post('/api/auth/register', async (req, res) => {
    try {
        const {
            full_name,
            username,
            email,
            phone,
            password,
            role,
            area,
            grade,
            teachingMode,
        } = req.body;

        if (
            typeof full_name !== 'string' ||
            typeof username !== 'string' ||
            typeof email !== 'string' ||
            typeof phone !== 'string' ||
            typeof password !== 'string' ||
            typeof role !== 'string' ||
            typeof area !== 'string'
        ) {
            return res.status(400).json({
                success: false,
                message: 'Please provide all required registration fields',
            });
        }

        const name = full_name.trim();
        const normalizedUsername = username.trim();
        const normalizedEmail = email.trim().toLowerCase();
        const normalizedPhone = phone.trim();
        const normalizedArea = area.trim();

        if (name.length < 2 || name.length > 100) {
            return res.status(400).json({
                success: false,
                message: 'Full name must be 2 to 100 characters',
            });
        }

        if (
            normalizedUsername.length < 4 ||
            normalizedUsername.length > 50 ||
            !/^[a-zA-Z0-9_]+$/.test(normalizedUsername)
        ) {
            return res.status(400).json({
                success: false,
                message: 'Username must be 4-50 characters using letters, numbers or underscores',
            });
        }

        if (
            normalizedEmail.length > 255 ||
            !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(normalizedEmail)
        ) {
            return res.status(400).json({
                success: false,
                message: 'Please provide a valid email address',
            });
        }

        if (!/^\+?[0-9]{10,15}$/.test(normalizedPhone)) {
            return res.status(400).json({
                success: false,
                message: 'Please provide a valid phone number',
            });
        }

        if (password.length < 8 || password.length > 72) {
            return res.status(400).json({
                success: false,
                message: 'Password must be 8 to 72 characters',
            });
        }

        if (!['student', 'tutor'].includes(role)) {
            return res.status(400).json({
                success: false,
                message: 'Role must be student or tutor',
            });
        }

        if (!normalizedArea || normalizedArea.length > 100) {
            return res.status(400).json({
                success: false,
                message: 'Please provide a valid area',
            });
        }


        const verifiedOtp = await pool.query(
            `SELECT id
     FROM email_otp_codes
     WHERE LOWER(email) = LOWER($1)
       AND verified_at IS NOT NULL
       AND consumed_at IS NULL
       AND expires_at > NOW()
       AND attempts < 5
     ORDER BY verified_at DESC
     LIMIT 1`,
            [normalizedEmail]
        );

        if (verifiedOtp.rows.length === 0) {
            return res.status(403).json({
                success: false,
                message: 'Please verify your email before registering.',
            });
        }


        const passwordHash = await bcrypt.hash(password, 12);

        const result = await pool.query(

            `INSERT INTO users
    (full_name, username, email, phone, password_hash,
     role, area, grade, teaching_mode, email_verified)
 VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, TRUE)
 RETURNING id, full_name, username, email, phone,
           role, area, grade, teaching_mode, email_verified, created_at`,

            [
                name,
                normalizedUsername,
                normalizedEmail,
                normalizedPhone,
                passwordHash,
                role,
                normalizedArea,
                typeof grade === 'string' ? grade : null,
                typeof teachingMode === 'string' ? teachingMode : null,
            ]
        );

        const user = result.rows[0];
        await pool.query(
            `UPDATE email_otp_codes
     SET consumed_at = NOW()
     WHERE id = $1
       AND verified_at IS NOT NULL
       AND consumed_at IS NULL`,
            [verifiedOtp.rows[0].id]
        );

        const token = jwt.sign(
            { role: user.role },
            process.env.JWT_SECRET,
            {
                subject: String(user.id),
                expiresIn: '7d',
                issuer: 'smarttutor-api',
                audience: 'smarttutor-app',
            }
        );

        return res.status(201).json({
            success: true,
            message: 'Registration successful',
            user,
            token,
        });
    } catch (error) {
        if (error.code === '23505') {
            return res.status(409).json({
                success: false,
                message: 'Email, username or phone number already exists',
            });
        }

        console.error('Registration failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Registration failed',
        });
    }
});


// Check whether a username is available
app.get('/api/auth/check-username', async (req, res) => {
    try {
        const username =
            typeof req.query.username === 'string'
                ? req.query.username.trim()
                : '';

        if (
            username.length < 4 ||
            username.length > 50 ||
            !/^[a-zA-Z0-9_]+$/.test(username)
        ) {
            return res.status(400).json({
                success: false,
                available: false,
                message:
                    'Username must be 4-50 characters using letters, numbers or underscores',
            });
        }

        const result = await pool.query(
            `SELECT EXISTS (
                SELECT 1
                FROM users
                WHERE LOWER(username) = LOWER($1)
            ) AS taken`,
            [username]
        );

        return res.json({
            success: true,
            available: !result.rows[0].taken,
        });
    } catch (error) {
        console.error('Username availability check failed:', error.message);

        return res.status(500).json({
            success: false,
            available: false,
            message: 'Unable to check username right now.',
        });
    }
});



// Login with email or username and password
app.post('/api/auth/login', async (req, res) => {
    try {
        const identifier =
            typeof req.body.identifier === 'string'
                ? req.body.identifier.trim()
                : typeof req.body.email === 'string'
                    ? req.body.email.trim()
                    : '';

        const { password } = req.body;

        if (
            !identifier ||
            identifier.length > 255 ||
            typeof password !== 'string' ||
            !password ||
            password.length > 72
        ) {
            return res.status(400).json({
                success: false,
                message: 'Valid email/username and password are required',
            });
        }

        const normalizedIdentifier = identifier.toLowerCase();

        const result = await pool.query(
            `SELECT id, full_name, username, email, phone,
                    password_hash, role, area, grade, teaching_mode
             FROM users
             WHERE LOWER(email) = $1
                OR LOWER(username) = $1
             LIMIT 1`,
            [normalizedIdentifier]
        );

        if (result.rows.length === 0) {
            return res.status(401).json({
                success: false,
                message: 'Invalid email/username or password',
            });
        }

        const user = result.rows[0];

        const passwordMatches = await bcrypt.compare(
            password,
            user.password_hash
        );

        if (!passwordMatches) {
            return res.status(401).json({
                success: false,
                message: 'Invalid email/username or password',
            });
        }

        if (!process.env.JWT_SECRET) {
            throw new Error('JWT_SECRET is not configured');
        }

        const token = jwt.sign(
            { role: user.role },
            process.env.JWT_SECRET,
            {
                subject: String(user.id),
                expiresIn: '7d',
                issuer: 'smarttutor-api',
                audience: 'smarttutor-app',
            }
        );

        return res.status(200).json({
            success: true,
            message: 'Login successful',
            user: {
                id: user.id,
                full_name: user.full_name,
                username: user.username,
                email: user.email,
                phone: user.phone,
                role: user.role,
                area: user.area,
                grade: user.grade,
                teaching_mode: user.teaching_mode,
            },
            token,
        });
    } catch (error) {
        console.error('Login failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'An internal server error occurred',
        });
    }
});


/**
 * Get the currently authenticated user's profile.
 */
app.get('/api/auth/me', requireAuth, async (req, res) => {
    try {
        const result = await pool.query(
            `SELECT id, full_name, username, email, phone,
                    role, area, grade, teaching_mode, created_at
             FROM users
             WHERE id = $1
             LIMIT 1`,
            [Number(req.auth.sub)]
        );

        if (result.rows.length === 0) {
            return res.status(404).json({
                success: false,
                message: 'User not found',
            });
        }

        return res.status(200).json({
            success: true,
            user: result.rows[0],
        });
    } catch (error) {
        console.error('Fetch current user failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Failed to fetch user profile',
        });
    }
});


/**
 * Update the currently authenticated user's profile.
 * Only editable profile fields can be changed.
 */
app.put('/api/auth/me', requireAuth, async (req, res) => {
    try {
        const allowedFields = [
            'full_name',
            'username',
            'email',
            'phone',
            'area',
            'grade',
            'teaching_mode',
        ];

        if (
            !req.body ||
            typeof req.body !== 'object' ||
            Array.isArray(req.body)
        ) {
            return res.status(400).json({
                success: false,
                message: 'A valid profile object is required.',
            });
        }

        const updates = [];
        const values = [];

        for (const field of allowedFields) {
            if (!Object.prototype.hasOwnProperty.call(req.body, field)) {
                continue;
            }

            const value = req.body[field];

            if (value !== null && typeof value !== 'string') {
                return res.status(400).json({
                    success: false,
                    message: `Invalid value for ${field}.`,
                });
            }

            const trimmed = value === null ? '' : value.trim();

            if (field === 'full_name' || field === 'email') {
                if (!trimmed) {
                    return res.status(400).json({
                        success: false,
                        message: `${field} cannot be empty.`,
                    });
                }
            }

            if (trimmed.length > 255) {
                return res.status(400).json({
                    success: false,
                    message: `${field} is too long.`,
                });
            }

            let normalized = trimmed;

            if (field === 'email') {
                normalized = trimmed.toLowerCase();
            }

            // Optional fields can be cleared by sending an empty string.
            if (
                ['username', 'phone', 'area', 'grade', 'teaching_mode']
                    .includes(field) &&
                normalized === ''
            ) {
                normalized = null;
            }

            values.push(normalized);
            updates.push(`${field} = $${values.length}`);
        }

        if (updates.length === 0) {
            return res.status(400).json({
                success: false,
                message: 'No profile fields were provided.',
            });
        }

        values.push(Number(req.auth.sub));

        const result = await pool.query(
            `UPDATE users
             SET ${updates.join(', ')}
             WHERE id = $${values.length}
             RETURNING id, full_name, username, email, phone,
                       role, area, grade, teaching_mode, created_at`,
            values
        );

        if (result.rows.length === 0) {
            return res.status(404).json({
                success: false,
                message: 'User not found.',
            });
        }

        return res.status(200).json({
            success: true,
            message: 'Profile updated successfully.',
            user: result.rows[0],
        });
    } catch (error) {
        if (error.code === '23505') {
            return res.status(409).json({
                success: false,
                message: 'That email or username is already in use.',
            });
        }

        console.error('Update profile failed:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Failed to update profile.',
        });
    }
});


/* =========================
   USER SETTINGS API
========================= */

// GET /api/settings
app.get('/api/settings', requireAuth, async (req, res) => {
    try {
        const userId = Number(req.auth.sub);

        // Create default settings for this user if none exist.
        await pool.query(
            `INSERT INTO user_settings (user_id)
             VALUES ($1)
             ON CONFLICT (user_id) DO NOTHING`,
            [userId]
        );

        const result = await pool.query(
            `SELECT notifications, email_updates, language
             FROM user_settings
             WHERE user_id = $1`,
            [userId]
        );

        const row = result.rows[0];

        return res.json({
            success: true,
            settings: {
                notifications: row.notifications,
                emailUpdates: row.email_updates,
                language: row.language,
            },
        });
    } catch (error) {
        console.error('Get settings error:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Could not load settings.',
        });
    }
});


// PUT /api/settings
app.put('/api/settings', requireAuth, async (req, res) => {
    try {
        const userId = Number(req.auth.sub);
        const { notifications, emailUpdates, language } = req.body;

        if (
            typeof notifications !== 'boolean' ||
            typeof emailUpdates !== 'boolean' ||
            typeof language !== 'string' ||
            language !== 'English'
        ) {
            return res.status(400).json({
                success: false,
                message: 'Invalid settings. Currently, only English is supported.',
            });
        }

        const result = await pool.query(
            `INSERT INTO user_settings
                (user_id, notifications, email_updates, language, updated_at)
             VALUES ($1, $2, $3, $4, NOW())
             ON CONFLICT (user_id)
             DO UPDATE SET
                notifications = EXCLUDED.notifications,
                email_updates = EXCLUDED.email_updates,
                language = EXCLUDED.language,
                updated_at = NOW()
             RETURNING notifications, email_updates, language`,
            [userId, notifications, emailUpdates, language]
        );

        const row = result.rows[0];

        return res.json({
            success: true,
            message: 'Settings saved successfully.',
            settings: {
                notifications: row.notifications,
                emailUpdates: row.email_updates,
                language: row.language,
            },
        });
    } catch (error) {
        console.error('Save settings error:', error.message);

        return res.status(500).json({
            success: false,
            message: 'Could not save settings.',
        });
    }
});



const server = createServer(app);
const io = new SocketIOServer(server);

attachRealtimeHandlers(io, pool, process.env.JWT_SECRET);

server.listen(PORT, '0.0.0.0', () => {
    console.log(`SmartTutor Backend running on port ${PORT}`);
    console.log(`Health API: http://localhost:${PORT}/api/health`);
});

setInterval(() => {
    console.log('SmartTutor server is alive');
}, 10000);
