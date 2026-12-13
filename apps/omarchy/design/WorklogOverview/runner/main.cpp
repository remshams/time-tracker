// Renders the day overview mockup to PNGs. It reuses the app's Theme and Format, so the
// mockup reads the same colors.toml files and formats durations the same way as tt-desktop.
// Usage: tt-overview-design <design directory> <output directory>
#include "Shared/Format.h"
#include "Shared/Theme.h"

#include <QDir>
#include <QEventLoop>
#include <QGuiApplication>
#include <QImage>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickView>
#include <QTimer>
#include <QUrl>
#include <cstdio>

namespace {

struct Scenario {
    const char *name;
    int width;
    int height;
};

struct ThemeChoice {
    const char *suffix;
    const char *directory;
};

void settle(int milliseconds) {
    QEventLoop loop;
    QTimer::singleShot(milliseconds, &loop, &QEventLoop::quit);
    loop.exec();
}

} // namespace

int main(int argc, char *argv[]) {
    if (qEnvironmentVariableIsEmpty("QT_QPA_PLATFORM")) {
        qputenv("QT_QPA_PLATFORM", "offscreen");
    }
    QGuiApplication app(argc, argv);
    if (argc < 3) {
        std::fprintf(stderr, "usage: %s <design directory> <output directory>\n", argv[0]);
        return 2;
    }
    const QDir design(QString::fromLocal8Bit(argv[1]));
    const QDir output(QString::fromLocal8Bit(argv[2]));
    QDir().mkpath(output.absolutePath());
    const QString filter = qEnvironmentVariable("SCENARIO_FILTER");

    // The app's first window size and its minimum size, from Tokens.qml.
    const Scenario scenarios[] = {
        {"today", 1100, 760},
        {"thursday", 1100, 760},
        {"selected", 1100, 760},
        {"small", 640, 420},
    };
    // Omarchy's default dark theme and its stock light theme.
    const ThemeChoice themes[] = {{"light", "themes/rose-pine"}, {"dark", "themes/tokyo-night"}};

    Format format;
    for (const ThemeChoice &choice : themes) {
        // Rounding 0 is Omarchy's default.
        Theme theme(design.absoluteFilePath(QString::fromLatin1(choice.directory)), 0);
        for (const Scenario &scenario : scenarios) {
            const QString name = QString::fromLatin1(scenario.name);
            if (!filter.isEmpty() && !name.startsWith(filter)) {
                continue;
            }
            QQuickView view;
            view.engine()->rootContext()->setContextProperty(QStringLiteral("theme"), &theme);
            view.engine()->rootContext()->setContextProperty(QStringLiteral("format"), &format);
            view.setInitialProperties({{QStringLiteral("scenario"), name}});
            view.setResizeMode(QQuickView::SizeRootObjectToView);
            view.resize(scenario.width, scenario.height);
            view.setSource(QUrl::fromLocalFile(design.absoluteFilePath(QStringLiteral("Overview.qml"))));
            if (view.status() != QQuickView::Ready) {
                for (const QQmlError &error : view.errors()) {
                    std::fprintf(stderr, "%s\n", qPrintable(error.toString()));
                }
                return 1;
            }
            view.show();
            settle(400);
            const QString path =
                output.absoluteFilePath(name + QLatin1Char('-') + QLatin1String(choice.suffix) + ".png");
            if (!view.grabWindow().save(path)) {
                std::fprintf(stderr, "couldn't write %s\n", qPrintable(path));
                return 1;
            }
            std::printf("%s\n", qPrintable(path));
        }
    }
    return 0;
}
