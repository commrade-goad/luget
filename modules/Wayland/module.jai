// libwayland-client, plus the protocol bindings generate.jai writes next to this file.

wl_interface :: struct {
    name:         *u8;
    version:      s32;
    method_count: s32;
    methods:      *wl_message;
    event_count:  s32;
    events:       *wl_message;
}

wl_message :: struct {
    name, signature: *u8;
    types: **wl_interface;
}

wl_argument :: union {
    i: s32;
    u: u32;
    f: s32;
    s: *u8;
    o: *void;
    n: u32;
    a: *wl_array;
    h: s32;
}

wl_array :: struct {
    size, alloc: u64;
    data: *void;
}

wl_proxy :: struct {}

wl_no_arguments: u8;  // An empty C string, for the signature of a message with none.

libwayland_client :: #library,system "libwayland-client";

wl_display_connect      :: (name: *u8) -> *wl_display #foreign libwayland_client;
wl_display_disconnect   :: (display: *wl_display) #foreign libwayland_client;
wl_display_get_fd       :: (display: *wl_display) -> s32 #foreign libwayland_client;
wl_display_roundtrip    :: (display: *wl_display) -> s32 #foreign libwayland_client;
wl_display_flush        :: (display: *wl_display) -> s32 #foreign libwayland_client;
wl_display_dispatch     :: (display: *wl_display) -> s32 #foreign libwayland_client;
wl_display_dispatch_pending :: (display: *wl_display) -> s32 #foreign libwayland_client;
wl_display_prepare_read :: (display: *wl_display) -> s32 #foreign libwayland_client;
wl_display_read_events  :: (display: *wl_display) -> s32 #foreign libwayland_client;
wl_display_cancel_read  :: (display: *wl_display) #foreign libwayland_client;

wl_proxy_marshal_array_flags :: (proxy: *wl_proxy, opcode: u32, interface_: *wl_interface, version: u32,
                                 flags: u32, args: *wl_argument) -> *wl_proxy #foreign libwayland_client;
wl_proxy_add_listener :: (proxy: *wl_proxy, implementation: *void, data: *void) -> s32 #foreign libwayland_client;
wl_proxy_destroy      :: (proxy: *wl_proxy) #foreign libwayland_client;
wl_proxy_get_version  :: (proxy: *wl_proxy) -> u32 #foreign libwayland_client;

#load "bindings.jai";
