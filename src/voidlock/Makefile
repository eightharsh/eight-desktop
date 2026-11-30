# voidlock - Eight screen locker for Wayland
PREFIX = /usr
PKG_CONFIG = pkg-config
PKGS = wayland-client xkbcommon pixman-1 fcft libpng libturbojpeg
PROTOCOLS = `$(PKG_CONFIG) --variable=pkgdatadir wayland-protocols`
SCANNER = `$(PKG_CONFIG) --variable=wayland_scanner wayland-scanner`

CFLAGS += -std=c11 -Wall -Wextra -Wno-unused-parameter `$(PKG_CONFIG) --cflags $(PKGS)`
LDLIBS += `$(PKG_CONFIG) --libs $(PKGS)` -lpam

all: voidlock

ext-session-lock-v1-client-protocol.h:
	$(SCANNER) client-header $(PROTOCOLS)/staging/ext-session-lock/ext-session-lock-v1.xml $@
ext-session-lock-v1-protocol.c:
	$(SCANNER) private-code $(PROTOCOLS)/staging/ext-session-lock/ext-session-lock-v1.xml $@

voidlock.o: voidlock.c config.h ext-session-lock-v1-client-protocol.h
voidlock: voidlock.o ext-session-lock-v1-protocol.o
	$(CC) $(LDFLAGS) -o $@ voidlock.o ext-session-lock-v1-protocol.o $(LDLIBS)

install: voidlock
	install -Dm755 voidlock $(DESTDIR)$(PREFIX)/bin/voidlock
	install -Dm644 voidlock.pam $(DESTDIR)$(PREFIX)/lib/pam.d/voidlock

clean:
	rm -f voidlock *.o ext-session-lock-v1-*

.PHONY: all install clean
