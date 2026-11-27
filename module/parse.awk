# Parse `dumpsys telephony.registry` -> one line per slot:
# slot|voice|data|rat|operator|channel|emergencyOnly|sigType|p1|p2|p3|level
function val(s, key,   i, r) {
    i = index(s, key "=")
    if (i == 0) return "-"
    r = substr(s, i + length(key) + 1)
    sub(/[ ,}].*$/, "", r)
    return r
}
function state(s) { sub(/^[0-9]+\(/, "", s); sub(/\)$/, "", s); return s }
/^  Phone Id=/ { split($0, a, "="); slot = a[2] + 0; seen[slot] = 1; next }
/^    mServiceState=/ {
    v[slot] = state(val($0, "mVoiceRegState"))
    d[slot] = state(val($0, "mDataRegState"))
    rat[slot] = val($0, "getRilDataRadioTechnology")
    sub(/^[0-9-]+\(/, "", rat[slot]); sub(/\)$/, "", rat[slot])
    op[slot] = val($0, "mOperatorAlphaShort")
    ch[slot] = val($0, "mChannelNumber")
    em[slot] = val($0, "mIsEmergencyOnly")
    next
}
/^    mSignalStrength=/ {
    s = $0
    if (index(s, "mNr=CellSignalStrengthNr")) {
        t = "NR"; i = index(s, "mNr="); s2 = substr(s, i)
        p1 = val(s2, "ssRsrp"); p2 = val(s2, "ssRsrq"); p3 = val(s2, "ssSinr"); lv = val(s2, "level")
        # NSA: LTE anchor is more relevant for stability
        if (index(s, "mLte=CellSignalStrengthLte")) {
            i = index(s, "mLte="); s3 = substr(s, i)
            t = "LTE+NR"; p1 = val(s3, "rsrp"); p2 = val(s3, "rsrq"); p3 = val(s3, "rssnr"); lv = val(s3, "level")
        }
    } else if (index(s, "mLte=CellSignalStrengthLte")) {
        t = "LTE"; i = index(s, "mLte="); s2 = substr(s, i)
        p1 = val(s2, "rsrp"); p2 = val(s2, "rsrq"); p3 = val(s2, "rssnr"); lv = val(s2, "level")
    } else if (index(s, "mWcdma=CellSignalStrengthWcdma")) {
        t = "WCDMA"; i = index(s, "mWcdma="); s2 = substr(s, i)
        p1 = val(s2, "rscp"); p2 = val(s2, "ecno"); p3 = val(s2, "ss"); lv = val(s2, "level")
    } else if (index(s, "mGsm=CellSignalStrengthGsm")) {
        t = "GSM"; i = index(s, "mGsm="); s2 = substr(s, i)
        p1 = val(s2, "rssi"); p2 = val(s2, "ber"); p3 = "-"; lv = val(s2, "level")
    } else { t = "NONE"; p1 = p2 = p3 = "-"; lv = "0" }
    st[slot] = t "|" p1 "|" p2 "|" p3 "|" lv
    next
}
END {
    for (k = 0; k < 4; k++) if (seen[k])
        print k "|" v[k] "|" d[k] "|" rat[k] "|" op[k] "|" ch[k] "|" em[k] "|" (st[k] == "" ? "NONE|-|-|-|0" : st[k])
}
