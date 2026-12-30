// The clipboard: ext-data-control where there is one (works without keyboard focus),
// the ordinary data device otherwise.

clipboard_attach :: () {
    if !app.seat  return;
    if app.data_control {
        control_device = ext_data_control_manager_v1_get_data_device(app.data_control, app.seat);
        ext_data_control_device_v1_add_listener(control_device, *control_device_listener, null);
    } else if app.data_devices {
        data_device = wl_data_device_manager_get_data_device(app.data_devices, app.seat);
        wl_data_device_add_listener(data_device, *data_device_listener, null);
    }
}

clipboard_set :: (text: string) {
    free(owned_text);
    owned_text = copy_string(text);

    if control_device {
        source := ext_data_control_manager_v1_create_data_source(app.data_control);
        ext_data_control_source_v1_add_listener(source, *control_source_listener, null);
        for MIME_TYPES  ext_data_control_source_v1_offer(source, it.data);
        ext_data_control_device_v1_set_selection(control_device, source);
        control_source = source;
    } else if data_device {
        source := wl_data_device_manager_create_data_source(app.data_devices);
        wl_data_source_add_listener(source, *data_source_listener, null);
        for MIME_TYPES  wl_data_source_offer(source, it.data);
        wl_data_device_set_selection(data_device, source, g_input_serial);
        data_source = source;
    }
    wl_display_flush(app.display);
}

// Returns a copy the caller frees.
clipboard_get :: () -> string {
    // Reading our own selection through the compositor would wait on ourselves.
    if control_source || data_source  return copy_string(owned_text);

    fds: [2] s32;
    if !selection.has_text || Posix.pipe(*fds) != 0  return "";
    defer Posix.close(fds[0]);

    if selection.control_offer  ext_data_control_offer_v1_receive(selection.control_offer, selection.mime.data, fds[1]);
    else                        wl_data_offer_receive(selection.data_offer, selection.mime.data, fds[1]);
    wl_display_flush(app.display);
    Posix.close(fds[1]);

    builder: String_Builder;
    buffer: [4096] u8;
    while true {
        wait: [1] Posix.pollfd;
        wait[0].fd     = fds[0];
        wait[0].events = Posix.POLLIN;
        if Posix.poll(wait.data, 1, 1000) <= 0  break;
        count := Posix.read(fds[0], buffer.data, buffer.count);
        if count <= 0  break;
        append(*builder, buffer.data, count);
        if builder_string_length(*builder) > MAX_PASTE  break;
    }
    return builder_to_string(*builder);
}

clipboard_listeners_init :: () {
    control_device_listener.data_offer = (data: *void, self: *ext_data_control_device_v1, offer: *ext_data_control_offer_v1) #c_call {
        push_context {
            incoming = .{control_offer = offer};
            ext_data_control_offer_v1_add_listener(offer, *control_offer_listener, null);
        }
    };
    control_device_listener.selection = (data: *void, self: *ext_data_control_device_v1, offer: *ext_data_control_offer_v1) #c_call {
        push_context {
            if selection.control_offer && selection.control_offer != offer  ext_data_control_offer_v1_destroy(selection.control_offer);
            selection = .{};
            if offer && offer == incoming.control_offer  selection = incoming;
        }
    };
    control_device_listener.primary_selection = (data: *void, self: *ext_data_control_device_v1, offer: *ext_data_control_offer_v1) #c_call {
        push_context {
            if offer  ext_data_control_offer_v1_destroy(offer);
        }
    };
    control_offer_listener.offer = (data: *void, self: *ext_data_control_offer_v1, mime: *u8) #c_call {
        push_context { note_mime(to_string(mime)); }
    };
    control_source_listener.send = (data: *void, self: *ext_data_control_source_v1, mime: *u8, fd: s32) #c_call {
        push_context { send_text(fd); }
    };
    control_source_listener.cancelled = (data: *void, self: *ext_data_control_source_v1) #c_call {
        push_context {
            if control_source == self  control_source = null;
            ext_data_control_source_v1_destroy(self);
        }
    };

    data_device_listener.data_offer = (data: *void, self: *wl_data_device, offer: *wl_data_offer) #c_call {
        push_context {
            incoming = .{data_offer = offer};
            wl_data_offer_add_listener(offer, *data_offer_listener, null);
        }
    };
    data_device_listener.selection = (data: *void, self: *wl_data_device, offer: *wl_data_offer) #c_call {
        push_context {
            if selection.data_offer && selection.data_offer != offer  wl_data_offer_destroy(selection.data_offer);
            selection = .{};
            if offer && offer == incoming.data_offer  selection = incoming;
        }
    };
    data_offer_listener.offer = (data: *void, self: *wl_data_offer, mime: *u8) #c_call {
        push_context { note_mime(to_string(mime)); }
    };
    data_source_listener.send = (data: *void, self: *wl_data_source, mime: *u8, fd: s32) #c_call {
        push_context { send_text(fd); }
    };
    data_source_listener.cancelled = (data: *void, self: *wl_data_source) #c_call {
        push_context {
            if data_source == self  data_source = null;
            wl_data_source_destroy(self);
        }
    };
}

#scope_file

MIME_TYPES :: string.["text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING"];
MAX_PASTE  :: 16 * 1024 * 1024;

Offer :: struct {
    control_offer: *ext_data_control_offer_v1;
    data_offer:    *wl_data_offer;
    mime:          string;
    has_text:      bool;
}

incoming, selection: Offer;
owned_text: string;

control_device: *ext_data_control_device_v1;
control_source: *ext_data_control_source_v1;
data_device:    *wl_data_device;
data_source:    *wl_data_source;

control_device_listener: ext_data_control_device_v1_listener;
control_offer_listener:  ext_data_control_offer_v1_listener;
control_source_listener: ext_data_control_source_v1_listener;
data_device_listener:    wl_data_device_listener;
data_offer_listener:     wl_data_offer_listener;
data_source_listener:    wl_data_source_listener;

// Keeps the best of the text types on offer: MIME_TYPES is in order of preference.
note_mime :: (mime: string) {
    for MIME_TYPES {
        if incoming.has_text && incoming.mime == it  break;
        if mime == it {
            incoming.mime     = it;
            incoming.has_text = true;
            break;
        }
    }
}

send_text :: (fd: s32) {
    defer Posix.close(fd);
    sent := 0;
    while sent < owned_text.count {
        wait: [1] Posix.pollfd;
        wait[0].fd     = fd;
        wait[0].events = Posix.POLLOUT;
        if Posix.poll(wait.data, 1, 1000) <= 0  break;
        count := Posix.write(fd, owned_text.data + sent, xx min(owned_text.count - sent, 4096));
        if count <= 0  break;
        sent += count;
    }
}
