# The offscreen renderer for the day overview mockup. It compiles the app's Theme and Format
# and nothing else, so it needs neither the Rust bridge nor the stores.
TEMPLATE = app
TARGET = tt-overview-design
QT += quick qml
CONFIG += c++20 warn_on

APP_SRC = $$PWD/../../../src
INCLUDEPATH += $$APP_SRC
SOURCES += $$PWD/main.cpp $$APP_SRC/Shared/Theme.cpp $$APP_SRC/Shared/Format.cpp
HEADERS += $$APP_SRC/Shared/Theme.h $$APP_SRC/Shared/Format.h
