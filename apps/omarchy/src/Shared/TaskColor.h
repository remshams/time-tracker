#pragma once

#include <QColor>
#include <QString>

namespace TaskColor {
// The task's color from a wheel of 24: 12 hues in 30 degree steps, each in a pale and a
// deep tone. A 64-bit FNV-1a hash of the task ID picks it. The color is OKLCH with a fixed
// chroma, and its lightness follows the appearance so that it reads on a dark and on a
// light background. The macOS app uses the same rule, so a task has one color in both
// apps, whatever the Omarchy theme is. The Omarchy bar widget is a separate plugin and
// still uses an older 7-color rule, so its colors can differ.
QColor colorFor(const QString &taskId, bool dark);

// The color's name, such as "deep mint": the hue name with a "pale " or "deep " prefix.
QString nameFor(const QString &taskId);
} // namespace TaskColor
