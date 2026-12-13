#include "Shared/TaskColor.h"

#include <QtMath>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>

namespace TaskColor {

namespace {
constexpr int hueSteps = 12;
constexpr int wheelSize = hueSteps * 2;
constexpr double chroma = 0.14;

int indexFor(const QString &taskId) {
    std::uint64_t hash = 0xcbf29ce484222325ULL;
    for (const char byte : taskId.toUtf8()) {
        hash ^= static_cast<std::uint8_t>(byte);
        hash *= 0x100000001b3ULL;
    }
    return static_cast<int>(hash % wheelSize);
}

double encode(double linear) {
    const double encoded = linear <= 0.0031308 ? 12.92 * linear : 1.055 * std::pow(linear, 1.0 / 2.4) - 0.055;
    return std::clamp(encoded, 0.0, 1.0);
}
} // namespace

QColor colorFor(const QString &taskId, bool dark) {
    const int index = indexFor(taskId);
    const bool deep = index >= hueSteps;
    const double lightness = dark ? (deep ? 0.68 : 0.82) : (deep ? 0.50 : 0.64);
    const double hue = qDegreesToRadians(25.0 + 30.0 * (index % hueSteps));
    const double a = chroma * std::cos(hue);
    const double b = chroma * std::sin(hue);

    const double l = std::pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3);
    const double m = std::pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3);
    const double s = std::pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3);

    return QColor::fromRgbF(encode(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
                            encode(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                            encode(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s));
}

QString nameFor(const QString &taskId) {
    static const std::array<const char *, hueSteps> hues{"red",  "orange", "yellow", "lime",   "green",   "mint",
                                                         "cyan", "azure",  "blue",   "violet", "magenta", "pink"};
    const int index = indexFor(taskId);
    const QString tone = index >= hueSteps ? QStringLiteral("deep ") : QStringLiteral("pale ");
    return tone + QString::fromLatin1(hues[index % hueSteps]);
}

} // namespace TaskColor
