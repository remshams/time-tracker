#include "Shared/TaskColor.h"

#include <array>
#include <cstdint>

namespace TaskColor {

namespace {
constexpr int hueSteps = 12;
constexpr int wheelSize = hueSteps * 2;

int indexFor(const QString &taskId) {
    std::uint64_t hash = 0xcbf29ce484222325ULL;
    for (const char byte : taskId.toUtf8()) {
        hash ^= static_cast<std::uint8_t>(byte);
        hash *= 0x100000001b3ULL;
    }
    return static_cast<int>(hash % wheelSize);
}
} // namespace

QColor colorFor(const QString &taskId) {
    const int index = indexFor(taskId);
    const bool dark = index / hueSteps == 1;
    const double hue = static_cast<double>(index % hueSteps) / hueSteps;
    return dark ? QColor::fromHsvF(hue, 0.90, 0.62) : QColor::fromHsvF(hue, 0.70, 0.92);
}

QString nameFor(const QString &taskId) {
    static const std::array<const char *, hueSteps> hues{"red",  "orange", "yellow", "lime",   "green",   "mint",
                                                         "cyan", "azure",  "blue",   "violet", "magenta", "rose"};
    const int index = indexFor(taskId);
    const QString tone = index / hueSteps == 1 ? QStringLiteral("dark ") : QStringLiteral("light ");
    return tone + QString::fromLatin1(hues[index % hueSteps]);
}

} // namespace TaskColor
