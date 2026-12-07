DROP TABLE IF EXISTS phone_otp_codes;

ALTER TABLE users
    DROP COLUMN IF EXISTS verification_required;
