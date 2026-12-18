// Exercise the desktop protocol on a private bus, including the service reply.
#include <gio/gio.h>
#include <string.h>

int wn_notify(const char *app, const char *title, const char *body, int sound);

static GDBusMessage *receive(GDBusConnection *bus, GDBusMessage *message, gboolean incoming,
                             gpointer data) {
    if (!incoming || g_strcmp0(g_dbus_message_get_member(message), "Notify"))
        return message;
    GVariant *args = g_dbus_message_get_body(message);
    g_assert_true(g_variant_is_of_type(args, G_VARIANT_TYPE("(susssasa{sv}i)")));
    const char *body, *title;
    g_variant_get_child(args, 3, "&s", &title);
    g_variant_get_child(args, 4, "&s", &body);
    g_assert_cmpstr(title, ==, "Alice");
    g_assert_cmpstr(body, ==, "a &lt; b &amp; c");
    GVariant *hints = g_variant_get_child_value(args, 6);
    int call = g_atomic_int_add((gint *)data, 1);
    if (call == 0) {
        gboolean muted;
        g_assert_true(g_variant_lookup(hints, "suppress-sound", "b", &muted) && muted);
    } else {
        const char *sound;
        g_assert_true(g_variant_lookup(hints, "sound-name", "&s", &sound));
        g_assert_cmpstr(sound, ==, "message-new-instant");
    }
    g_variant_unref(hints);
    GDBusMessage *reply = g_dbus_message_new_method_reply(message);
    g_dbus_message_set_body(reply, g_variant_new("(u)", 1u));
    g_assert_true(g_dbus_connection_send_message(bus, reply, 0, NULL, NULL));
    g_object_unref(reply);
    g_object_unref(message);
    return NULL;
}

int main(void) {
    GTestDBus *session = g_test_dbus_new(G_TEST_DBUS_NONE);
    g_test_dbus_up(session);
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    g_assert_nonnull(bus);
    gint calls = 0;
    guint filter = g_dbus_connection_add_filter(bus, receive, &calls, NULL);
    GVariant *reply = g_dbus_connection_call_sync(
        bus, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
        g_variant_new("(su)", "org.freedesktop.Notifications", 0u), G_VARIANT_TYPE("(u)"), 0, 1000,
        NULL, NULL);
    g_assert_nonnull(reply);
    g_variant_unref(reply);
    for (int sound = 0; sound <= 1; ++sound)
        g_assert_true(wn_notify("White Noise", "Alice", "a < b & c", sound));
    g_assert_cmpint(g_atomic_int_get(&calls), ==, 2);
    g_dbus_connection_remove_filter(bus, filter);
    g_object_unref(bus);
    g_test_dbus_down(session);
    g_object_unref(session);
    return 0;
}
