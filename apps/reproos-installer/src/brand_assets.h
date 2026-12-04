#pragma once

#include <QtCore/QList>
#include <QtCore/QRectF>
#include <QtCore/QString>
#include <QtGui/QColor>
#include <QtGui/QPainterPath>
#include <QtQuick/QQuickPaintedItem>

class QQmlApplicationEngine;

struct BrandFonts {
    QString display;
    QString body;
    QString mono;
    QString fallback;
};

struct ParsedSvgVector {
    QRectF viewBox;
    QList<QPainterPath> paths;

    bool isValid() const {
        return !paths.isEmpty() && viewBox.width() > 0.0 && viewBox.height() > 0.0;
    }
};

// Loads the self-hosted ReproOS brand TTF fonts (Funnel Display, Geist,
// Fragment Mono) from embedded Qt resources plus the optional DejaVu fallback.
BrandFonts registerBrandFonts();

// Registers the ReproOS.Brand QML types (ReproOsWordmark) and exposes the
// resolved font family names to QML context properties.
void registerBrandAssets(QQmlApplicationEngine &engine, const BrandFonts &fonts);

// Parses a bundled SVG resource (e.g. ":/assets/brand/REPRO-OS.svg") into
// cached QPainterPaths without requiring Qt6::Svg at runtime.
ParsedSvgVector loadBundledSvgVector(const QString &resourcePath);

class ReproOsWordmarkItem : public QQuickPaintedItem {
    Q_OBJECT
    Q_PROPERTY(QString source READ source WRITE setSource NOTIFY sourceChanged)
    Q_PROPERTY(QColor color READ color WRITE setColor NOTIFY colorChanged)
    Q_PROPERTY(bool centered READ centered WRITE setCentered NOTIFY centeredChanged)
    Q_PROPERTY(int pathCount READ pathCount NOTIFY geometryChanged)
    Q_PROPERTY(qreal aspectRatio READ aspectRatio NOTIFY geometryChanged)

public:
    explicit ReproOsWordmarkItem(QQuickItem *parent = nullptr);

    QString source() const { return m_source; }
    void setSource(const QString &source);

    QColor color() const { return m_color; }
    void setColor(const QColor &color);

    bool centered() const { return m_centered; }
    void setCentered(bool centered);

    int pathCount() const { return m_vector.paths.size(); }
    qreal aspectRatio() const;

    void paint(QPainter *painter) override;

signals:
    void sourceChanged();
    void colorChanged();
    void centeredChanged();
    void geometryChanged();

private:
    void reloadSvg();

    QString m_source;
    QColor m_color;
    bool m_centered = false;
    ParsedSvgVector m_vector;
};
