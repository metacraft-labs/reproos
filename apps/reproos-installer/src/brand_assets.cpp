#include "brand_assets.h"

#include <QtCore/QFile>
#include <QtCore/QHash>
#include <QtCore/QMutex>
#include <QtCore/QMutexLocker>
#include <QtCore/QXmlStreamReader>
#include <QtGui/QFontDatabase>
#include <QtGui/QPainter>
#include <QtQml/QQmlApplicationEngine>
#include <QtQml/QQmlContext>
#include <QtQml/qqml.h>

#include <algorithm>
#include <cctype>
#include <cstdlib>

namespace {

QString normalizeResourcePath(const QString &path) {
    if (path.startsWith(QStringLiteral("qrc:/")))
        return QStringLiteral(":") + path.mid(4);
    if (path.startsWith(QStringLiteral("qrc:")))
        return path.mid(3);
    return path;
}

class SvgPathParser {
public:
    explicit SvgPathParser(const QString &d) : m_data(d.toLatin1()) {}

    QPainterPath parse() {
        QPainterPath path;
        path.setFillRule(Qt::WindingFill);

        QPointF cur(0.0, 0.0);
        QPointF subpathStart(0.0, 0.0);
        QPointF lastCtrl(0.0, 0.0);
        char prevCmd = 0;
        char cmd = 0;

        while (true) {
            skipSeparators();
            if (m_pos >= m_data.size())
                break;

            const char ch = m_data[m_pos];
            if (std::isalpha(static_cast<unsigned char>(ch))) {
                cmd = ch;
                ++m_pos;
            } else if (cmd == 0) {
                break;
            }

            switch (cmd) {
            case 'M':
            case 'm': {
                double x = 0.0, y = 0.0;
                if (!readNumber(x) || !readNumber(y))
                    return path;
                if (cmd == 'm') {
                    cur += QPointF(x, y);
                } else {
                    cur = QPointF(x, y);
                }
                path.moveTo(cur);
                subpathStart = cur;
                lastCtrl = cur;
                prevCmd = cmd;
                // Per SVG spec, subsequent coordinate pairs after M/m are L/l.
                cmd = (cmd == 'm') ? 'l' : 'L';
                break;
            }
            case 'L':
            case 'l': {
                double x = 0.0, y = 0.0;
                if (!readNumber(x) || !readNumber(y))
                    return path;
                if (cmd == 'l') {
                    cur += QPointF(x, y);
                } else {
                    cur = QPointF(x, y);
                }
                path.lineTo(cur);
                lastCtrl = cur;
                prevCmd = cmd;
                break;
            }
            case 'H':
            case 'h': {
                double x = 0.0;
                if (!readNumber(x))
                    return path;
                cur.setX(cmd == 'h' ? cur.x() + x : x);
                path.lineTo(cur);
                lastCtrl = cur;
                prevCmd = cmd;
                break;
            }
            case 'V':
            case 'v': {
                double y = 0.0;
                if (!readNumber(y))
                    return path;
                cur.setY(cmd == 'v' ? cur.y() + y : y);
                path.lineTo(cur);
                lastCtrl = cur;
                prevCmd = cmd;
                break;
            }
            case 'C':
            case 'c': {
                double x1 = 0.0, y1 = 0.0, x2 = 0.0, y2 = 0.0, x = 0.0, y = 0.0;
                if (!readNumber(x1) || !readNumber(y1) ||
                    !readNumber(x2) || !readNumber(y2) ||
                    !readNumber(x) || !readNumber(y))
                    return path;
                QPointF c1(x1, y1);
                QPointF c2(x2, y2);
                QPointF end(x, y);
                if (cmd == 'c') {
                    c1 += cur;
                    c2 += cur;
                    end += cur;
                }
                path.cubicTo(c1, c2, end);
                lastCtrl = c2;
                cur = end;
                prevCmd = cmd;
                break;
            }
            case 'S':
            case 's': {
                double x2 = 0.0, y2 = 0.0, x = 0.0, y = 0.0;
                if (!readNumber(x2) || !readNumber(y2) ||
                    !readNumber(x) || !readNumber(y))
                    return path;
                QPointF c1 = cur;
                if (prevCmd == 'C' || prevCmd == 'c' || prevCmd == 'S' || prevCmd == 's') {
                    c1 = QPointF(2.0 * cur.x() - lastCtrl.x(),
                                 2.0 * cur.y() - lastCtrl.y());
                }
                QPointF c2(x2, y2);
                QPointF end(x, y);
                if (cmd == 's') {
                    c2 += cur;
                    end += cur;
                }
                path.cubicTo(c1, c2, end);
                lastCtrl = c2;
                cur = end;
                prevCmd = cmd;
                break;
            }
            case 'Z':
            case 'z': {
                path.closeSubpath();
                cur = subpathStart;
                lastCtrl = cur;
                prevCmd = cmd;
                cmd = 0;
                break;
            }
            default:
                return path;
            }
        }
        return path;
    }

private:
    void skipSeparators() {
        while (m_pos < m_data.size()) {
            const unsigned char c = static_cast<unsigned char>(m_data[m_pos]);
            if (std::isspace(c) || c == ',')
                ++m_pos;
            else
                break;
        }
    }

    bool readNumber(double &out) {
        skipSeparators();
        if (m_pos >= m_data.size())
            return false;

        const char *start = m_data.constData() + m_pos;
        char *end = nullptr;
        out = std::strtod(start, &end);
        if (end == start)
            return false;
        m_pos = static_cast<int>(end - m_data.constData());
        return true;
    }

    QByteArray m_data;
    int m_pos = 0;
};

QString loadEmbeddedFont(const QString &resourcePath, const QString &fallback) {
    const int id = QFontDatabase::addApplicationFont(resourcePath);
    if (id >= 0) {
        const QStringList families = QFontDatabase::applicationFontFamilies(id);
        if (!families.isEmpty())
            return families.first();
    }
    return fallback;
}

} // namespace

BrandFonts registerBrandFonts() {
    BrandFonts fonts;
    const QString fallbackFile = qEnvironmentVariable(
        "REPROOS_INSTALLER_FONT_FILE",
        QStringLiteral("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"));
    fonts.fallback = QStringLiteral("DejaVu Sans");
    if (!fallbackFile.isEmpty()) {
        const int fallbackId = QFontDatabase::addApplicationFont(fallbackFile);
        if (fallbackId >= 0) {
            const QStringList families = QFontDatabase::applicationFontFamilies(fallbackId);
            if (!families.isEmpty())
                fonts.fallback = families.first();
        }
    }

    fonts.display = loadEmbeddedFont(
        QStringLiteral(":/assets/fonts/FunnelDisplay-latin.ttf"),
        fonts.fallback);
    fonts.body = loadEmbeddedFont(
        QStringLiteral(":/assets/fonts/Geist-latin.ttf"),
        fonts.fallback);
    fonts.mono = loadEmbeddedFont(
        QStringLiteral(":/assets/fonts/FragmentMono-Regular.ttf"),
        QStringLiteral("monospace"));
    return fonts;
}

void registerBrandAssets(QQmlApplicationEngine &engine, const BrandFonts &fonts) {
    static bool typesRegistered = false;
    if (!typesRegistered) {
        qmlRegisterType<ReproOsWordmarkItem>("ReproOS", 1, 0, "ReproOsWordmark");
        typesRegistered = true;
    }
    engine.rootContext()->setContextProperty(
        QStringLiteral("brandFontDisplay"), fonts.display);
    engine.rootContext()->setContextProperty(
        QStringLiteral("brandFontBody"), fonts.body);
    engine.rootContext()->setContextProperty(
        QStringLiteral("brandFontMono"), fonts.mono);
}

ParsedSvgVector loadBundledSvgVector(const QString &resourcePath) {
    const QString normalized = normalizeResourcePath(resourcePath);

    static QMutex cacheMutex;
    static QHash<QString, ParsedSvgVector> cache;
    {
        QMutexLocker locker(&cacheMutex);
        auto it = cache.constFind(normalized);
        if (it != cache.constEnd())
            return it.value();
    }

    ParsedSvgVector result;
    QFile file(normalized);
    if (!file.open(QIODevice::ReadOnly))
        return result;

    QXmlStreamReader xml(&file);
    while (!xml.atEnd()) {
        xml.readNext();
        if (!xml.isStartElement())
            continue;

        const QStringView name = xml.name();
        if (name == QLatin1String("svg")) {
            const QString vb = xml.attributes().value(QLatin1String("viewBox")).toString().trimmed();
            if (!vb.isEmpty()) {
                const QStringList parts = vb.split(QLatin1Char(' '), Qt::SkipEmptyParts);
                if (parts.size() == 4) {
                    result.viewBox = QRectF(
                        parts[0].toDouble(), parts[1].toDouble(),
                        parts[2].toDouble(), parts[3].toDouble());
                }
            }
            if (result.viewBox.width() <= 0.0 || result.viewBox.height() <= 0.0) {
                const double w = xml.attributes().value(QLatin1String("width")).toDouble();
                const double h = xml.attributes().value(QLatin1String("height")).toDouble();
                if (w > 0.0 && h > 0.0)
                    result.viewBox = QRectF(0.0, 0.0, w, h);
            }
        } else if (name == QLatin1String("path")) {
            const QString d = xml.attributes().value(QLatin1String("d")).toString();
            if (!d.isEmpty()) {
                SvgPathParser parser(d);
                QPainterPath p = parser.parse();
                if (!p.isEmpty())
                    result.paths.append(p);
            }
        }
    }

    if (result.isValid()) {
        QMutexLocker locker(&cacheMutex);
        cache.insert(normalized, result);
    }
    return result;
}

ReproOsWordmarkItem::ReproOsWordmarkItem(QQuickItem *parent)
    : QQuickPaintedItem(parent)
    , m_source(QStringLiteral(":/assets/brand/REPRO-OS.svg"))
    , m_color(QStringLiteral("#F7F6F5")) {
    setAntialiasing(true);
    setSmooth(true);
    setMipmap(true);
    setRenderTarget(QQuickPaintedItem::Image);
    reloadSvg();
}

void ReproOsWordmarkItem::setSource(const QString &source) {
    if (m_source == source)
        return;
    m_source = source;
    emit sourceChanged();
    reloadSvg();
}

void ReproOsWordmarkItem::setColor(const QColor &color) {
    if (m_color == color)
        return;
    m_color = color;
    emit colorChanged();
    update();
}

void ReproOsWordmarkItem::setCentered(bool centered) {
    if (m_centered == centered)
        return;
    m_centered = centered;
    emit centeredChanged();
    update();
}

qreal ReproOsWordmarkItem::aspectRatio() const {
    if (m_vector.viewBox.height() > 0.0)
        return m_vector.viewBox.width() / m_vector.viewBox.height();
    return 397.0 / 57.0;
}

void ReproOsWordmarkItem::reloadSvg() {
    m_vector = loadBundledSvgVector(m_source);
    if (m_vector.isValid()) {
        setImplicitWidth(m_vector.viewBox.width());
        setImplicitHeight(m_vector.viewBox.height());
    }
    emit geometryChanged();
    update();
}

void ReproOsWordmarkItem::paint(QPainter *painter) {
    if (!m_vector.isValid() || width() <= 0.0 || height() <= 0.0)
        return;

    const QRectF vb = m_vector.viewBox;
    const qreal scale = std::min(width() / vb.width(), height() / vb.height());
    if (scale <= 0.0)
        return;

    const qreal drawnW = vb.width() * scale;
    const qreal drawnH = vb.height() * scale;
    const qreal offsetX = m_centered ? (width() - drawnW) * 0.5 : 0.0;
    const qreal offsetY = (height() - drawnH) * 0.5;

    painter->save();
    painter->setRenderHint(QPainter::Antialiasing, true);
    painter->setRenderHint(QPainter::SmoothPixmapTransform, true);
    painter->translate(offsetX, offsetY);
    painter->scale(scale, scale);
    painter->translate(-vb.x(), -vb.y());
    painter->setPen(Qt::NoPen);
    painter->setBrush(m_color);

    for (const QPainterPath &path : m_vector.paths)
        painter->drawPath(path);

    painter->restore();
}
