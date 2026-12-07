function normalizePhone(phone) {
    if (typeof phone !== 'string') return null;

    const input = phone.trim();
    if (!/^[+\d\s-]+$/.test(input)) return null;
    let digits = input.replace(/\D/g, '');
    if (digits.startsWith('00880')) digits = digits.slice(5);
    else if (digits.startsWith('880')) digits = digits.slice(3);
    if (digits.startsWith('0')) digits = digits.slice(1);

    if (!/^1[3-9]\d{8}$/.test(digits)) return null;
    return { local: digits, e164: `+880${digits}` };
}

module.exports = { normalizePhone };
