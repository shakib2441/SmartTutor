const weights = {
    subject: 35,
    classLevel: 20,
    location: 15,
    mode: 10,
    fee: 10,
    quality: 10,
};

function normalizeText(value) {
    return typeof value === 'string'
        ? value.trim().toLowerCase().replace(/\s+/g, ' ')
        : '';
}

function preferenceValue(override, profileValue) {
    const value = override === undefined ? profileValue : override;
    const normalized = normalizeText(value);
    return normalized && normalized !== 'not specified' ? value.trim() : null;
}

function feeCompatibility(fee, minFee, maxFee) {
    if (!Number.isFinite(fee)) return 0;
    if (minFee == null && maxFee == null) return null;
    if (minFee != null && fee < minFee) {
        return maxFee == null
            ? Math.max(0, fee / Math.max(minFee, 1))
            : Math.max(0, 1 - (minFee - fee) / Math.max(maxFee - minFee, 1));
    }
    if (maxFee != null && fee > maxFee) {
        return minFee == null
            ? Math.max(0, maxFee / Math.max(fee, 1))
            : Math.max(0, 1 - (fee - maxFee) / Math.max(maxFee - minFee, 1));
    }
    return 1;
}

function isModeCompatible(preferredMode, tutorMode) {
    const preferred = normalizeText(preferredMode);
    const tutor = normalizeText(tutorMode);
    if (!preferred || !tutor) return false;
    if (preferred === 'both' || tutor === 'both') return true;
    const canonical = (mode) => mode === 'home' ? 'offline' : mode;
    return canonical(preferred) === canonical(tutor);
}

function scoreTutor(tutor, preferences) {
    const reasons = ['Currently available'];
    let score = 0;
    let possible = weights.quality;

    const addMatch = (key, matched, reason) => {
        possible += weights[key];
        if (matched > 0) score += weights[key] * matched;
        if (reason) reasons.push(reason);
    };

    if (preferences.subject) {
        const subject = normalizeText(tutor.subject);
        const preferred = normalizeText(preferences.subject);
        const match = subject === preferred ? 1 :
            subject && preferred &&
            (subject.includes(preferred) || preferred.includes(subject)) ? 0.5 : 0;
        addMatch('subject', match, match === 1
            ? `Matches your ${preferences.subject} subject`
            : match > 0 ? `Related to your ${preferences.subject} subject` : null);
    }

    if (preferences.classLevel) {
        const taughtLevels = typeof tutor.class_level === 'string'
            ? tutor.class_level.split(',').map(normalizeText)
            : [];
        const match = taughtLevels.includes(
            normalizeText(preferences.classLevel)
        ) ? 1 : 0;
        addMatch('classLevel', match, match ? `Teaches ${preferences.classLevel}` : null);
    }

    if (preferences.location) {
        const location = normalizeText(tutor.location);
        const preferred = normalizeText(preferences.location);
        const match = location === preferred ? 1 :
            location && preferred &&
            (location.includes(preferred) || preferred.includes(location)) ? 0.5 : 0;
        addMatch('location', match, match === 1
            ? `Located in ${preferences.location}`
            : match > 0 ? `Nearby your preferred area (${preferences.location})` : null);
    }

    if (preferences.mode) {
        const match = isModeCompatible(preferences.mode, tutor.teaching_mode) ? 1 : 0;
        addMatch('mode', match, match ? `Offers ${preferences.mode} lessons` : null);
    }

    if (preferences.minFee != null || preferences.maxFee != null) {
        const match = feeCompatibility(
            Number(tutor.monthly_fee),
            preferences.minFee,
            preferences.maxFee
        );
        addMatch('fee', match, match === 1
            ? 'Fits your monthly fee preference'
            : match > 0 ? 'Close to your monthly fee preference' : null);
    }

    const rating = Number(tutor.rating);
    const reviewCount = Number(tutor.review_count);
    const ratingPoints = Number.isFinite(rating)
        ? Math.max(0, Math.min(5, rating)) / 5 * 7
        : 0;
    const reviewPoints = Number.isFinite(reviewCount) && reviewCount > 0
        ? Math.min(1, Math.log1p(reviewCount) / Math.log1p(50)) * 3
        : 0;
    score += ratingPoints + reviewPoints;

    if (rating > 0 && reviewCount > 0) {
        reasons.push(`Rated ${rating.toFixed(1)}/5 from ${reviewCount} reviews`);
    } else if (rating > 0) {
        reasons.push(`Profile rating ${rating.toFixed(1)}/5`);
    }

    return {
        tutor,
        score: Math.round(score / possible * 1000) / 10,
        reasons,
    };
}

function rankTutors(tutors, preferences, limit = 10) {
    return tutors
        .filter((tutor) => tutor.is_available === true)
        .map((tutor) => scoreTutor(tutor, preferences))
        .sort((a, b) =>
            b.score - a.score ||
            Number(b.tutor.rating || 0) - Number(a.tutor.rating || 0) ||
            Number(b.tutor.review_count || 0) - Number(a.tutor.review_count || 0) ||
            Number(a.tutor.id) - Number(b.tutor.id)
        )
        .slice(0, limit);
}

function createTutorRecommendationsHandler(pool) {
    return async function recommendTutors(req, res) {
        if (req.auth.role !== 'student') {
            return res.status(403).json({
                success: false,
                message: 'Only student accounts can access tutor recommendations',
            });
        }

        try {
            const {
                subject,
                class_level,
                location,
                mode,
                min_fee,
                max_fee,
                limit = '10',
            } = req.query;

            const parseText = (value, maxLength) => {
                if (value === undefined) return undefined;
                if (typeof value !== 'string') return NaN;
                const text = value.trim();
                return text && Array.from(text).length <= maxLength
                    ? text
                    : NaN;
            };
            const subjectOverride = parseText(subject, 100);
            const classOverride = parseText(class_level, 30);
            const locationOverride = parseText(location, 100);
            if (
                (subject !== undefined && typeof subjectOverride !== 'string') ||
                (class_level !== undefined && typeof classOverride !== 'string') ||
                (location !== undefined && typeof locationOverride !== 'string')
            ) {
                return res.status(400).json({
                    success: false,
                    message: 'Subject, class_level, and location must be non-empty text within their length limits',
                });
            }

            const normalizedMode = mode === undefined
                ? undefined
                : typeof mode === 'string' ? mode.trim().toLowerCase() : null;
            if (
                mode !== undefined &&
                !['online', 'offline', 'home', 'both'].includes(normalizedMode)
            ) {
                return res.status(400).json({
                    success: false,
                    message: 'mode must be online, offline, home, or both',
                });
            }

            const parseFee = (value) => {
                if (value === undefined) return null;
                if (typeof value !== 'string' ||
                    !/^(?:\d+(?:\.\d*)?|\.\d+)$/.test(value.trim())) {
                    return NaN;
                }
                const parsed = Number(value);
                return Number.isFinite(parsed) && parsed <= 1000000000
                    ? parsed
                    : NaN;
            };
            const minFee = parseFee(min_fee);
            const maxFee = parseFee(max_fee);
            if (
                (min_fee !== undefined && !Number.isFinite(minFee)) ||
                (max_fee !== undefined && !Number.isFinite(maxFee)) ||
                (minFee !== null && maxFee !== null && minFee > maxFee)) {
                return res.status(400).json({
                    success: false,
                    message: 'Fee limits must be non-negative numbers and min_fee cannot exceed max_fee',
                });
            }

            if (
                typeof limit !== 'string' ||
                !/^\d+$/.test(limit) ||
                Number(limit) < 1 ||
                Number(limit) > 20
            ) {
                return res.status(400).json({
                    success: false,
                    message: 'limit must be between 1 and 20',
                });
            }

            const studentResult = await pool.query(
                `SELECT area, grade, teaching_mode
                 FROM users
                 WHERE id = $1 AND role = 'student'
                 LIMIT 1`,
                [Number(req.auth.sub)]
            );
            if (studentResult.rows.length === 0) {
                return res.status(403).json({
                    success: false,
                    message: 'Student account not found',
                });
            }

            const student = studentResult.rows[0];
            const preferences = {
                subject: subjectOverride ?? null,
                classLevel: preferenceValue(classOverride, student.grade),
                location: preferenceValue(locationOverride, student.area),
                mode: normalizedMode ?? preferenceValue(undefined, student.teaching_mode),
                minFee,
                maxFee,
            };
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
                    t.bio,
                    t.intro_video_url,
                    t.profile_image_key,
                    t.profile_image_url,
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
                 WHERE t.is_available = TRUE`,
                []
            );
            const recommendations = rankTutors(
                result.rows,
                preferences,
                Number(limit)
            );

            return res.json({
                success: true,
                preferences,
                recommendations,
            });
        } catch (error) {
            console.error('Tutor recommendations failed:', error.message);
            return res.status(500).json({
                success: false,
                message: 'Failed to generate tutor recommendations',
            });
        }
    };
}

module.exports = {
    createTutorRecommendationsHandler,
    rankTutors,
    scoreTutor,
};
