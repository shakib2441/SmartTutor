CREATE TABLE bookings (
    id BIGSERIAL PRIMARY KEY,
    student_user_id BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    tutor_id BIGINT NOT NULL REFERENCES tutors(id) ON DELETE CASCADE,
    subject TEXT NOT NULL CHECK (char_length(subject) BETWEEN 1 AND 100),
    requested_date DATE NOT NULL,
    requested_time TEXT NOT NULL,
    message TEXT,
    status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'accepted', 'rejected', 'cancelled')),
    tutor_response TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT bookings_requested_time_valid CHECK (
        requested_time ~ '^(0?[1-9]|1[0-2]):[0-5][0-9] [AP]M$'
    ),
    CONSTRAINT bookings_message_length_valid CHECK (
        message IS NULL OR char_length(message) <= 500
    ),
    CONSTRAINT bookings_response_length_valid CHECK (
        tutor_response IS NULL OR char_length(tutor_response) <= 500
    )
);

CREATE INDEX bookings_student_created_idx
    ON bookings(student_user_id, created_at DESC);
CREATE INDEX bookings_tutor_created_idx
    ON bookings(tutor_id, created_at DESC);
CREATE UNIQUE INDEX bookings_active_slot_unique_idx
    ON bookings(tutor_id, requested_date, requested_time)
    WHERE status IN ('pending', 'accepted');
