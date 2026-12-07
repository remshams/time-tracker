TEMPLATE = app
TARGET = tt-desktop-tests
QT += testlib
CONFIG += testcase

include(../sources.pri)

# Every test file registers its test class with TestRegistry.
SOURCES += $$files($$PWD/*.cpp)
HEADERS += $$files($$PWD/*.h)
INCLUDEPATH += $$PWD
# View tests load the QML files from the source tree.
DEFINES += TT_SOURCE_DIR=\\\"$$PWD/../src\\\"
