#include <gio/gio.h>

// Called on a worker. Require a session bus so GLib never launches a bus
// process in a confined or headless session.
int wn_notify(const char *app, const char *title, const char *body, int sound) {
    const char *address = g_getenv("DBUS_SESSION_BUS_ADDRESS");
    char *fallback = NULL;
    if (!address || !*address) {
        const char *runtime = g_getenv("XDG_RUNTIME_DIR");
        if (!runtime || !g_path_is_absolute(runtime))
            return 0;
        char *escaped = g_dbus_address_escape_value(runtime);
        fallback = g_strdup_printf("unix:path=%s/bus", escaped);
        g_free(escaped);
        address = fallback;
    }
    GDBusConnection *bus = NULL;
    char **endpoints = g_strsplit(address, ";", -1);
    for (int i = 0; endpoints[i] && !bus; ++i) {
        if (g_str_has_prefix(endpoints[i], "unix:"))
            bus = g_dbus_connection_new_for_address_sync(
                endpoints[i],
                G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT |
                    G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
                NULL, NULL, NULL);
    }
    g_strfreev(endpoints);
    g_free(fallback);
    if (!bus)
        return 0;

    GVariantBuilder hints;
    g_variant_builder_init(&hints, G_VARIANT_TYPE_VARDICT);
    if (sound)
        g_variant_builder_add(&hints, "{sv}", "sound-name",
                              g_variant_new_string("message-new-instant"));
    else
        g_variant_builder_add(&hints, "{sv}", "suppress-sound", g_variant_new_boolean(TRUE));

    // The notification body supports markup. Message text must stay literal.
    char *escaped = g_markup_escape_text(body, -1);
    GVariant *args =
        g_variant_new("(susssasa{sv}i)", app, 0u, "", title, escaped, NULL, &hints, -1);
    g_free(escaped);
    GVariant *reply = g_dbus_connection_call_sync(
        bus, "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
        "org.freedesktop.Notifications", "Notify", args, G_VARIANT_TYPE("(u)"),
        G_DBUS_CALL_FLAGS_NONE, 5000, NULL, NULL);
    g_object_unref(bus);
    if (!reply)
        return 0;
    g_variant_unref(reply);
    return 1;
}
