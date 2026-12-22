hex_digit :: (c: u8) -> int {
    if c >= #char "0" && c <= #char "9" return c - #char "0";
    if c >= #char "a" && c <= #char "f" return c - #char "a" + 10;
    if c >= #char "A" && c <= #char "F" return c - #char "A" + 10;
    return -1;
}

// "#rgb", "#rrggbb" or "#rrggbbaa" (the # is optional).
parse_hex_color :: (text: string) -> Vector4 {
    s := text;
    if s.count && s[0] == #char "#" s = slice(s, 1, s.count - 1);
    v: [8] int;
    n := min(s.count, 8);
    for 0..n - 1 { v[it] = hex_digit(s[it]); if v[it] < 0 return .{1, 1, 1, 1}; }
    if s.count == 3 return .{cast(float) (v[0] * 17) / 255, cast(float) (v[1] * 17) / 255, cast(float) (v[2] * 17) / 255, 1};
    if s.count == 6 || s.count == 8 {
        c: Vector4 = .{1, 1, 1, 1};
        c.x = cast(float) (v[0] * 16 + v[1]) / 255;
        c.y = cast(float) (v[2] * 16 + v[3]) / 255;
        c.z = cast(float) (v[4] * 16 + v[5]) / 255;
        if s.count == 8 c.w = cast(float) (v[6] * 16 + v[7]) / 255;
        return c;
    }
    return .{1, 1, 1, 1};
}
