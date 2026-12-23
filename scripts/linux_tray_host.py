#!/usr/bin/python3
"""A stand-in desktop panel for scripts/linux_desktop_check.sh.

Owns org.kde.StatusNotifierWatcher, and once an icon registers, picks "Open Lunar" and
then "Quit Lunar" from its menu over D-Bus, as a panel does when the user clicks them.
"""
import sys

import dbus
import dbus.mainloop.glib
import dbus.service
from gi.repository import GLib

WATCHER = "org.kde.StatusNotifierWatcher"
PROPERTIES = "org.freedesktop.DBus.Properties"
MENU = "com.canonical.dbusmenu"


def log(*words):
    print("tray host:", *words, file=sys.stderr, flush=True)


class Watcher(dbus.service.Object):
    @dbus.service.method(WATCHER, in_signature="s", sender_keyword="sender")
    def RegisterStatusNotifierItem(self, service, sender=None):
        log("registered", service, "from", sender)
        path = service if service.startswith("/") else "/StatusNotifierItem"
        GLib.timeout_add(1500, self.pick, sender, path, "Open Lunar")
        GLib.timeout_add(4000, self.pick, sender, path, "Quit Lunar")

    @dbus.service.method(PROPERTIES, in_signature="ss", out_signature="v")
    def Get(self, interface, name):
        return self.GetAll(interface)[name]

    @dbus.service.method(PROPERTIES, in_signature="s", out_signature="a{sv}")
    def GetAll(self, _interface):
        return {"IsStatusNotifierHostRegistered": dbus.Boolean(True), "ProtocolVersion": dbus.Int32(0),
                "RegisteredStatusNotifierItems": dbus.Array([], signature="s")}

    @dbus.service.signal(WATCHER, signature="s")
    def StatusNotifierItemRegistered(self, service):
        pass

    def pick(self, owner, path, label, tries=10):
        """Click `label`; asynchronous, since Lunar answers between its frames."""
        bus = self.connection

        def failed(error):
            log(label, "failed:", error)
            if tries > 1:
                GLib.timeout_add(500, self.pick, owner, path, label, tries - 1)

        def layout(_revision, root):
            for item, props, _children in root[2]:
                if str(props.get("label", "")).replace("_", "") == label:
                    log("clicking", label)
                    menu.Event(item, "clicked", dbus.String("", variant_level=1), dbus.UInt32(0),
                               dbus_interface=MENU, reply_handler=lambda: None, error_handler=failed)
                    return
            failed("not in the menu: %r" % (root,))

        def found(menu_path):
            nonlocal menu
            menu = bus.get_object(owner, menu_path, introspect=False)
            menu.GetLayout(dbus.Int32(0), dbus.Int32(-1), dbus.Array([], signature="s"), dbus_interface=MENU,
                           reply_handler=layout, error_handler=failed)

        menu = None
        item = bus.get_object(owner, path, introspect=False)
        item.Get("org.kde.StatusNotifierItem", "Menu", dbus_interface=PROPERTIES,
                 reply_handler=found, error_handler=failed)
        return False


dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
session = dbus.SessionBus()
name = dbus.service.BusName(WATCHER, session)
Watcher(session, "/StatusNotifierWatcher")
log("ready")
GLib.MainLoop().run()
