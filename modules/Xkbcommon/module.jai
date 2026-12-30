// The part of libxkbcommon a Wayland client needs.

xkb_context       :: struct {}
xkb_keymap        :: struct {}
xkb_state         :: struct {}
xkb_compose_table :: struct {}
xkb_compose_state :: struct {}

XKB_KEYMAP_FORMAT_TEXT_V1       :: cast(u32) 1;
XKB_KEYSYM_NO_FLAGS             :: cast(u32) 0;
XKB_KEYSYM_CASE_INSENSITIVE     :: cast(u32) 1;
XKB_STATE_MODS_EFFECTIVE        :: cast(u32) 8;
XKB_STATE_LAYOUT_EFFECTIVE      :: cast(u32) 128;
XKB_COMPOSE_FEED_ACCEPTED       :: cast(u32) 1;
XKB_COMPOSE_COMPOSING           :: cast(s32) 1;
XKB_COMPOSE_COMPOSED            :: cast(s32) 2;
XKB_COMPOSE_CANCELLED           :: cast(s32) 3;

libxkbcommon :: #library,system "libxkbcommon";

xkb_context_new             :: (flags: u32) -> *xkb_context #foreign libxkbcommon;
xkb_keymap_new_from_string  :: (context_: *xkb_context, string_: *u8, format: u32, flags: u32) -> *xkb_keymap #foreign libxkbcommon;
xkb_keymap_unref            :: (keymap: *xkb_keymap) #foreign libxkbcommon;
xkb_keymap_key_repeats      :: (keymap: *xkb_keymap, key: u32) -> s32 #foreign libxkbcommon;
xkb_keymap_key_get_syms_by_level :: (keymap: *xkb_keymap, key: u32, layout: u32, level: u32, syms: **u32) -> s32 #foreign libxkbcommon;
xkb_state_new               :: (keymap: *xkb_keymap) -> *xkb_state #foreign libxkbcommon;
xkb_state_unref             :: (state: *xkb_state) #foreign libxkbcommon;
xkb_state_update_mask       :: (state: *xkb_state, depressed: u32, latched: u32, locked: u32, depressed_layout: u32, latched_layout: u32, locked_layout: u32) -> u32 #foreign libxkbcommon;
xkb_state_key_get_one_sym   :: (state: *xkb_state, key: u32) -> u32 #foreign libxkbcommon;
xkb_state_key_get_layout    :: (state: *xkb_state, key: u32) -> u32 #foreign libxkbcommon;
xkb_state_key_get_utf8      :: (state: *xkb_state, key: u32, buffer: *u8, size: u64) -> s32 #foreign libxkbcommon;
xkb_state_mod_name_is_active :: (state: *xkb_state, name: *u8, type: u32) -> s32 #foreign libxkbcommon;
xkb_keysym_from_name        :: (name: *u8, flags: u32) -> u32 #foreign libxkbcommon;
xkb_compose_table_new_from_locale :: (context_: *xkb_context, locale: *u8, flags: u32) -> *xkb_compose_table #foreign libxkbcommon;
xkb_compose_state_new       :: (table: *xkb_compose_table, flags: u32) -> *xkb_compose_state #foreign libxkbcommon;
xkb_compose_state_feed      :: (state: *xkb_compose_state, keysym: u32) -> u32 #foreign libxkbcommon;
xkb_compose_state_get_status :: (state: *xkb_compose_state) -> s32 #foreign libxkbcommon;
xkb_compose_state_get_utf8  :: (state: *xkb_compose_state, buffer: *u8, size: u64) -> s32 #foreign libxkbcommon;
xkb_compose_state_reset     :: (state: *xkb_compose_state) #foreign libxkbcommon;
