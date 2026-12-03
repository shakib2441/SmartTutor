CREATE TABLE notifications (
    id BIGSERIAL PRIMARY KEY,
    recipient_user_id BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    type TEXT NOT NULL CHECK (type IN (
        'booking_request',
        'booking_accepted',
        'booking_rejected',
        'booking_cancelled',
        'tutor_comment'
    )),
    title VARCHAR(120) NOT NULL,
    message VARCHAR(500) NOT NULL,
    related_entity_type TEXT NOT NULL CHECK (
        related_entity_type IN ('booking', 'tutor_comment')
    ),
    related_entity_id BIGINT NOT NULL,
    related_tutor_id INTEGER REFERENCES tutors(id) ON DELETE SET NULL,
    is_read BOOLEAN NOT NULL DEFAULT FALSE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT notifications_recipient_event_unique UNIQUE (
        recipient_user_id,
        type,
        related_entity_type,
        related_entity_id
    )
);

CREATE INDEX notifications_recipient_created_idx
    ON notifications(recipient_user_id, id DESC);
CREATE INDEX notifications_unread_recipient_idx
    ON notifications(recipient_user_id, id DESC)
    WHERE is_read = FALSE;
