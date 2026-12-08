function createTutorProfileHandler(pool) {
    return async function createTutorProfile(req, res) {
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
                           profile_image_key, profile_image_url,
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
    };
}

function createTutorProfileUpdateHandler(pool) {
    return async function updateTutorProfile(req, res) {
        if (req.auth?.role !== 'tutor') {
            return res.status(403).json({
                success: false,
                message: 'Only tutor accounts can update tutor profiles.',
            });
        }

        const userId = Number(req.auth.sub);
        if (!Number.isSafeInteger(userId) || userId < 1) {
            return res.status(401).json({
                success: false,
                message: 'Invalid authentication token.',
            });
        }

        const input = validateTutorProfileUpdate(req.body);
        if (typeof input === 'string') {
            return res.status(400).json({ success: false, message: input });
        }

        let client;
        let transactionOpen = false;
        try {
            client = await pool.connect();
            await client.query('BEGIN');
            transactionOpen = true;

            const user = await client.query(
                `SELECT id
                 FROM users
                 WHERE id = $1 AND role = 'tutor'
                 FOR UPDATE`,
                [userId]
            );
            if (!user.rows.length) {
                await client.query('ROLLBACK');
                transactionOpen = false;
                return res.status(404).json({
                    success: false,
                    message: 'Tutor account not found.',
                });
            }

            const profiles = await client.query(
                `SELECT id
                 FROM tutors
                 WHERE user_id = $1
                 FOR UPDATE`,
                [userId]
            );
            if (profiles.rows.length !== 1) {
                await client.query('ROLLBACK');
                transactionOpen = false;
                return res.status(profiles.rows.length ? 409 : 404).json({
                    success: false,
                    message: profiles.rows.length
                        ? 'Multiple tutor profiles are linked to this account.'
                        : 'Tutor profile not found.',
                });
            }

            const tutorId = profiles.rows[0].id;
            const updated = await client.query(
                `UPDATE tutors
                 SET subject = $1,
                     class_level = $2,
                     location = $3,
                     monthly_fee = $4,
                     education = $5,
                     experience_years = $6,
                     bio = $7,
                     intro_video_url = $8,
                     is_available = $9
                 WHERE id = $10
                   AND user_id = $11
                   AND EXISTS (
                       SELECT 1 FROM users
                       WHERE id = $11 AND role = 'tutor'
                   )
                 RETURNING id`,
                [
                    input.subject,
                    input.classLevel,
                    input.location,
                    input.monthlyFee,
                    input.education,
                    input.experienceYears,
                    input.bio,
                    input.introVideoUrl,
                    input.isAvailable,
                    tutorId,
                    userId,
                ]
            );
            if (!updated.rows.length) {
                await client.query('ROLLBACK');
                transactionOpen = false;
                return res.status(404).json({
                    success: false,
                    message: 'Tutor profile not found.',
                });
            }

            const updatedUser = await client.query(
                `UPDATE users
                 SET area = $1, teaching_mode = $2
                 WHERE id = $3 AND role = 'tutor'
                 RETURNING id`,
                [input.location, input.teachingMode, userId]
            );
            if (!updatedUser.rows.length) {
                await client.query('ROLLBACK');
                transactionOpen = false;
                return res.status(404).json({
                    success: false,
                    message: 'Tutor account not found.',
                });
            }

            const result = await client.query(
                `SELECT t.id, t.user_id, t.name, t.subject, t.class_level,
                        t.location, t.monthly_fee, t.rating, t.is_available,
                        t.education, t.experience_years, t.bio,
                        t.intro_video_url, t.profile_image_key,
                        t.profile_image_url, t.latitude, t.longitude,
                        u.teaching_mode,
                        (
                            SELECT COUNT(*)::int
                            FROM tutor_ratings tr
                            WHERE tr.tutor_id = t.id
                        ) AS review_count
                 FROM tutors t
                 JOIN users u ON u.id = t.user_id AND u.role = 'tutor'
                 WHERE t.id = $1 AND t.user_id = $2`,
                [tutorId, userId]
            );
            if (!result.rows.length) {
                await client.query('ROLLBACK');
                transactionOpen = false;
                return res.status(404).json({
                    success: false,
                    message: 'Tutor profile not found.',
                });
            }

            await client.query('COMMIT');
            transactionOpen = false;
            return res.status(200).json({
                success: true,
                tutor: result.rows[0],
            });
        } catch (error) {
            if (client && transactionOpen) {
                try {
                    await client.query('ROLLBACK');
                } catch (rollbackError) {
                    console.error('Tutor profile update rollback failed:', rollbackError.message);
                }
            }
            if (error.code === '23514' || error.code === '22001') {
                return res.status(400).json({
                    success: false,
                    message: 'Tutor profile fields are invalid.',
                });
            }
            console.error('Tutor profile update failed:', error.message);
            return res.status(500).json({
                success: false,
                message: 'Failed to update tutor profile.',
            });
        } finally {
            client?.release();
        }
    };
}

function validateTutorProfileUpdate(body) {
    if (!body || typeof body !== 'object' || Array.isArray(body)) {
        return 'A valid tutor profile object is required.';
    }

    const subject = typeof body.subject === 'string' ? body.subject.trim() : '';
    if (!subject || subject.length > 100) {
        return 'Subject must contain 1 to 100 characters.';
    }
    const classLevel = typeof body.class_level === 'string'
        ? body.class_level.trim()
        : '';
    if (!classLevel || classLevel.length > 30) {
        return 'Class level must contain 1 to 30 characters.';
    }
    const location = typeof body.location === 'string'
        ? body.location.trim()
        : '';
    if (!location || location.length > 100) {
        return 'Location must contain 1 to 100 characters.';
    }

    if (!Number.isSafeInteger(body.monthly_fee) ||
        body.monthly_fee < 0 || body.monthly_fee > 1000000000) {
        return 'Monthly fee must be a whole number between 0 and 1000000000.';
    }
    if (
        body.education != null &&
        (typeof body.education !== 'string' || body.education.trim().length > 150)
    ) {
        return 'Education must be a string of up to 150 characters.';
    }
    if (
        body.experience_years != null &&
        (!Number.isInteger(body.experience_years) ||
            body.experience_years < 0 || body.experience_years > 60)
    ) {
        return 'Experience must be a whole number between 0 and 60.';
    }
    if (!['home', 'online', 'both'].includes(body.teaching_mode)) {
        return 'Choose Home, Online, or Both for teaching mode.';
    }
    if (typeof body.is_available !== 'boolean') {
        return 'Availability must be selected.';
    }
    if (body.bio != null &&
        (typeof body.bio !== 'string' || body.bio.trim().length > 1000)) {
        return 'Introduction must be 1000 characters or fewer.';
    }
    const bio = typeof body.bio === 'string' ? body.bio.trim() || null : null;
    const education = typeof body.education === 'string'
        ? body.education.trim() || null
        : null;
    const introVideoUrl = typeof body.intro_video_url === 'string'
        ? body.intro_video_url.trim() || null
        : null;
    if (
        body.intro_video_url != null &&
        (typeof body.intro_video_url !== 'string' ||
            body.intro_video_url.trim().length > 500 ||
            !isYoutubeUrl(introVideoUrl))
    ) {
        return 'Enter a valid YouTube video URL.';
    }

    return {
        subject,
        classLevel,
        location,
        monthlyFee: body.monthly_fee,
        education,
        experienceYears: body.experience_years ?? null,
        bio: bio || null,
        introVideoUrl,
        isAvailable: body.is_available,
        teachingMode: body.teaching_mode,
    };
}

function isYoutubeUrl(value) {
    if (!value) return true;
    let url;
    try {
        url = new URL(value);
    } catch {
        return false;
    }
    if (!['https:', 'http:'].includes(url.protocol)) return false;

    const videoIdPattern = /^[A-Za-z0-9_-]{11}$/;
    const host = url.hostname.toLowerCase();
    if (host === 'youtu.be') {
        return videoIdPattern.test(url.pathname.split('/').filter(Boolean)[0] || '');
    }
    if (![
        'youtube.com',
        'www.youtube.com',
        'm.youtube.com',
        'youtube-nocookie.com',
        'www.youtube-nocookie.com',
    ].includes(host)) {
        return false;
    }
    if (url.pathname === '/watch') {
        return videoIdPattern.test(url.searchParams.get('v') || '');
    }
    const match = url.pathname.match(/^\/(?:embed|shorts|live)\/([^/]+)\/?$/);
    return Boolean(match && videoIdPattern.test(match[1]));
}

module.exports = {
    createTutorProfileHandler,
    createTutorProfileUpdateHandler,
    validateTutorProfileUpdate,
};
