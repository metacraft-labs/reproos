#include "brand_assets.h"
#include "installer_state.h"

#include <QtCore/QCoreApplication>
#include <QtCore/QDirIterator>
#include <QtCore/QElapsedTimer>
#include <QtCore/QEventLoop>
#include <QtCore/QFile>
#include <QtCore/QMetaObject>
#include <QtCore/QTimer>
#include <QtCore/QUrl>
#include <QtGui/QColor>
#include <QtGui/QFont>
#include <QtGui/QGuiApplication>
#include <QtQml/QQmlApplicationEngine>
#include <QtQml/QQmlContext>
#include <QtQuick/QQuickItem>
#include <QtQuick/QQuickWindow>

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <vector>

namespace {

int g_failures = 0;
BrandFonts g_brandFonts;

void check(bool condition, const char *expr, const char *file, int line) {
    if (!condition) {
        std::fprintf(stderr, "FAIL %s:%d: %s\n", file, line, expr);
        ++g_failures;
    }
}

#define CHECK(expr) check((expr), #expr, __FILE__, __LINE__)

void flushEvents(int ms = 30) {
    QEventLoop loop;
    QTimer::singleShot(ms, &loop, &QEventLoop::quit);
    loop.exec();
}

QQuickWindow *loadMainWindow(QQmlApplicationEngine &engine,
                             InstallerState &state,
                             const QString &startupScreenId) {
    registerBrandAssets(engine, g_brandFonts);
    engine.rootContext()->setContextProperty("installerState", &state);
    engine.rootContext()->setContextProperty("startupScreenId", startupScreenId);
    engine.rootContext()->setContextProperty("visualCaptureMode", true);
    engine.rootContext()->setContextProperty("previewMode", true);
    engine.load(QUrl(QStringLiteral("qrc:/qml/main.qml")));
    if (engine.rootObjects().isEmpty()) {
        std::fprintf(stderr, "FAIL: main.qml produced no root objects\n");
        ++g_failures;
        return nullptr;
    }
    auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
    if (!window) {
        std::fprintf(stderr, "FAIL: root object is not a QQuickWindow\n");
        ++g_failures;
        return nullptr;
    }
    window->setWidth(1280);
    window->setHeight(800);
    flushEvents(40);
    return window;
}

void testPasswordValidationGating() {
    InstallerState state;
    state.setDryRun(true);
    state.setUsername("repro");
    state.setFullName("Repro User");
    state.setTargetDevice("/dev/vda");
    state.setAvailableDisks({"vda 64G VirtIO_System_Disk Red_Hat"});

    QQmlApplicationEngine engine;
    QQuickWindow *window = loadMainWindow(engine, state, "users");
    if (!window) return;

    auto *continueBtn = window->findChild<QQuickItem *>("continueButton");
    auto *confirmField = window->findChild<QQuickItem *>("confirmPasswordField");
    auto *guardLabel = window->findChild<QQuickItem *>("footerGuardLabel");
    CHECK(continueBtn != nullptr);
    CHECK(confirmField != nullptr);
    CHECK(guardLabel != nullptr);
    if (!continueBtn || !confirmField || !guardLabel) return;

    // Both password fields empty -> valid and Continue enabled.
    CHECK(state.passwordsMatch());
    CHECK(!state.passwordMismatch());
    CHECK(continueBtn->isEnabled());
    CHECK(!confirmField->property("invalid").toBool());
    CHECK(!guardLabel->isVisible());

    // Password non-empty + Confirm blank -> Continue MUST be disabled with amber warning ring.
    state.setPassword("repro-secret");
    state.setPasswordConfirmation("");
    flushEvents(20);
    CHECK(!state.passwordsMatch());
    CHECK(!state.passwordMismatch());
    CHECK(!continueBtn->isEnabled());
    CHECK(!confirmField->property("invalid").toBool());
    CHECK(confirmField->property("warning").toBool());
    CHECK(guardLabel->isVisible());
    if (auto *bg = confirmField->property("background").value<QObject *>()) {
        if (auto *borderObj = bg->property("border").value<QObject *>()) {
            CHECK(borderObj->property("color").value<QColor>() == QColor("#f1b85b"));
        }
    }

    // Password mismatch + Confirm focused -> Continue disabled & red error border (not green).
    state.setPasswordConfirmation("repro-wrong");
    confirmField->forceActiveFocus();
    flushEvents(20);
    CHECK(!state.passwordsMatch());
    CHECK(state.passwordMismatch());
    CHECK(!continueBtn->isEnabled());
    CHECK(confirmField->property("invalid").toBool());
    CHECK(!confirmField->property("warning").toBool());
    auto *confirmBg = confirmField->property("background").value<QObject *>();
    CHECK(confirmBg != nullptr);
    if (confirmBg) {
        auto *borderObj = confirmBg->property("border").value<QObject *>();
        CHECK(borderObj != nullptr);
        if (borderObj) {
            const QColor borderColor = borderObj->property("color").value<QColor>();
            CHECK(borderColor == QColor("#ff7474"));
        }
    }

    // Matching passwords -> Continue enabled & invalid cleared.
    state.setPasswordConfirmation("repro-secret");
    flushEvents(20);
    CHECK(state.passwordsMatch());
    CHECK(!state.passwordMismatch());
    CHECK(continueBtn->isEnabled());
    CHECK(!confirmField->property("invalid").toBool());
    CHECK(!guardLabel->isVisible());
}

void testDiskGuardAndAmberKicker() {
    InstallerState state;
    state.setDryRun(true);
    state.setTargetDevice("/dev/vda");
    state.setAvailableDisks({"vda 64G VirtIO_System_Disk Red_Hat"});
    state.setWipeAcknowledged(false);

    QQmlApplicationEngine engine;
    QQuickWindow *window = loadMainWindow(engine, state, "disk");
    if (!window) return;

    auto *continueBtn = window->findChild<QQuickItem *>("continueButton");
    auto *diskPage = window->findChild<QQuickItem *>("diskPage");
    CHECK(continueBtn != nullptr);
    CHECK(diskPage != nullptr);
    if (!continueBtn || !diskPage) return;

    CHECK(!continueBtn->isEnabled());
    const QColor eyebrowColor = diskPage->property("eyebrowColor").value<QColor>();
    CHECK(eyebrowColor == QColor("#f1b85b"));

    state.setWipeAcknowledged(true);
    flushEvents(20);
    CHECK(continueBtn->isEnabled());
}

void testInstallCompletionStateAndBackDisabled() {
    InstallerState state;
    state.setDryRun(true);
    state.setHostname("repro-test");
    state.setUsername("repro");
    state.setFullName("Repro User");
    state.setPassword("visual-fixture");
    state.setPasswordConfirmation("visual-fixture");
    state.setTargetDevice("/dev/vda");
    state.setAvailableDisks({"vda 64G VirtIO_System_Disk Red_Hat"});
    state.setWipeAcknowledged(true);
    state.setPreviewStepDelayMs(0);

    QQmlApplicationEngine engine;
    QQuickWindow *window = loadMainWindow(engine, state, "install");
    if (!window) return;

    auto *backBtn = window->findChild<QQuickItem *>("backButton");
    auto *continueBtn = window->findChild<QQuickItem *>("continueButton");
    auto *installPage = window->findChild<QQuickItem *>("installPage");
    auto *progressBar = window->findChild<QQuickItem *>("installProgressBar");
    auto *progressFill = window->findChild<QQuickItem *>("installProgressFill");
    CHECK(backBtn != nullptr);
    CHECK(continueBtn != nullptr);
    CHECK(installPage != nullptr);
    CHECK(progressBar != nullptr);
    CHECK(progressFill != nullptr);
    if (!backBtn || !continueBtn || !installPage || !progressBar || !progressFill) return;

    // Pre-install: Back enabled, Continue disabled, pre-install subtitle shown.
    CHECK(backBtn->isEnabled());
    CHECK(!continueBtn->isEnabled());
    CHECK(installPage->property("description").toString().contains("Starting installation erases"));

    // Run synchronous dry-run install.
    state.install();
    flushEvents(40);

    CHECK(!state.installRunning());
    CHECK(std::fabs(state.installProgress() - 1.0) < 0.001);
    CHECK(!backBtn->isEnabled());
    CHECK(continueBtn->isEnabled());
    const QString postDesc = installPage->property("description").toString();
    CHECK(!postDesc.contains("Starting installation erases"));
    CHECK(postDesc.contains("completed"));
    CHECK(progressBar->isVisible());
    CHECK(progressBar->width() > 100.0);
    CHECK(std::fabs(progressFill->width() - progressBar->width()) < 2.0);
}

void testPreviewStepDelayMsPacing() {
    InstallerState state;
    state.setDryRun(true);
    state.setHostname("repro-paced");
    state.setUsername("repro");
    state.setFullName("Repro User");
    state.setPassword("visual-fixture");
    state.setPasswordConfirmation("visual-fixture");
    state.setTargetDevice("/dev/vda");
    state.setAvailableDisks({"vda 64G VirtIO_System_Disk Red_Hat"});
    state.setWipeAcknowledged(true);
    state.setPreviewStepDelayMs(35);

    QQmlApplicationEngine engine;
    QQuickWindow *window = loadMainWindow(engine, state, "install");
    if (!window) return;

    auto *backBtn = window->findChild<QQuickItem *>("backButton");
    auto *continueBtn = window->findChild<QQuickItem *>("continueButton");
    CHECK(backBtn != nullptr);
    CHECK(continueBtn != nullptr);
    if (!backBtn || !continueBtn) return;

    std::vector<qreal> seenProgress;
    bool completed = false;
    QEventLoop loop;

    QObject::connect(&state, &InstallerState::installProgressChanged, &loop, [&]() {
        seenProgress.push_back(state.installProgress());
    });
    QObject::connect(&state, &InstallerState::installComplete, &loop, [&]() {
        completed = true;
        loop.quit();
    });

    QTimer safetyTimeout;
    safetyTimeout.setSingleShot(true);
    QObject::connect(&safetyTimeout, &QTimer::timeout, &loop, &QEventLoop::quit);
    safetyTimeout.start(5000);

    QElapsedTimer elapsed;
    elapsed.start();
    state.install();

    // Immediately after install() returns with delay > 0, install must still be running at Phase 1.
    CHECK(state.installRunning());
    CHECK(state.installProgress() > 0.0 && state.installProgress() < 1.0);
    CHECK(!backBtn->isEnabled());
    CHECK(!continueBtn->isEnabled());

    loop.exec();
    const qint64 elapsedMs = elapsed.elapsed();
    flushEvents(20);

    CHECK(completed);
    CHECK(elapsedMs >= 150);
    CHECK(!state.installRunning());
    CHECK(std::fabs(state.installProgress() - 1.0) < 0.001);
    CHECK(state.installStatus() == QStringLiteral("Install complete"));
    CHECK(!backBtn->isEnabled());
    CHECK(continueBtn->isEnabled());

    const QString log = state.installLog();
    CHECK(log.contains("Phase 1:"));
    CHECK(log.contains("Phase 2:"));
    CHECK(log.contains("Phase 3:"));
    CHECK(log.contains("Phase 4:"));
    CHECK(log.contains("Phase 5:"));
    CHECK(log.contains("Phase 6:"));
    CHECK(log.contains("install complete"));

    // Verify monotonic progression across all 6 phases + completion.
    const std::vector<qreal> expected = {0.1, 0.3, 0.45, 0.6, 0.85, 0.95, 1.0};
    for (qreal target : expected) {
        bool found = false;
        for (qreal observed : seenProgress) {
            if (std::fabs(observed - target) < 0.001) {
                found = true;
                break;
            }
        }
        CHECK(found);
    }
}

QQuickItem *findQuickItem(QQuickItem *root, const QString &name) {
    if (!root) return nullptr;
    if (root->objectName() == name) return root;
    for (QQuickItem *child : root->childItems()) {
        if (QQuickItem *found = findQuickItem(child, name))
            return found;
    }
    return nullptr;
}

void testSidebarCompletedCheckmarks() {
    InstallerState state;
    state.setDryRun(true);

    QQmlApplicationEngine engine;
    QQuickWindow *window = loadMainWindow(engine, state, "finished");
    if (!window) return;

    for (int i = 0; i < 9; ++i) {
        auto *badge = findQuickItem(
            window->contentItem(), QString("stepBadge_%1").arg(i));
        CHECK(badge != nullptr);
        if (badge) {
            const QString text = badge->property("text").toString();
            CHECK(text == QStringLiteral("\u2713"));
            CHECK(text != QStringLiteral("ok"));
        }
    }
    auto *lastBadge = findQuickItem(window->contentItem(), "stepBadge_9");
    CHECK(lastBadge != nullptr);
    if (lastBadge) {
        CHECK(lastBadge->property("text").toString() == QStringLiteral("10"));
    }
}

void testBrandLogoAndTypography() {
    // Verify official bundled SVG wordmarks parse all 8 geometric paths cleanly.
    const ParsedSvgVector lightSvg = loadBundledSvgVector(
        QStringLiteral(":/assets/brand/REPRO-OS.svg"));
    const ParsedSvgVector darkSvg = loadBundledSvgVector(
        QStringLiteral(":/assets/brand/REPRO-OS-dark.svg"));
    CHECK(lightSvg.isValid());
    CHECK(darkSvg.isValid());
    CHECK(lightSvg.paths.size() == 8);
    CHECK(darkSvg.paths.size() == 8);
    CHECK(std::fabs(lightSvg.viewBox.width() - 397.0) < 0.5);
    CHECK(std::fabs(lightSvg.viewBox.height() - 57.0) < 0.5);

    // Verify self-hosted ReproOS brand fonts registered cleanly.
    CHECK(g_brandFonts.display.contains(QStringLiteral("Funnel Display"), Qt::CaseInsensitive));
    CHECK(g_brandFonts.body.contains(QStringLiteral("Geist"), Qt::CaseInsensitive));
    CHECK(g_brandFonts.mono.contains(QStringLiteral("Fragment Mono"), Qt::CaseInsensitive));

    // Verify zero em-dashes in embedded QML UI copy.
    QDirIterator qmlIt(QStringLiteral(":/qml"), {QStringLiteral("*.qml")},
                       QDir::Files, QDirIterator::Subdirectories);
    int qmlChecked = 0;
    while (qmlIt.hasNext()) {
        QFile file(qmlIt.next());
        CHECK(file.open(QIODevice::ReadOnly));
        const QString content = QString::fromUtf8(file.readAll());
        CHECK(!content.contains(QChar(0x2014)));
        CHECK(!content.contains(QStringLiteral("\\u2014")));
        ++qmlChecked;
    }
    CHECK(qmlChecked >= 15);

    // Verify Welcome screen has warm Metacraft ground + sidebar & hero SVG wordmarks.
    {
        InstallerState state;
        state.setDryRun(true);
        QQmlApplicationEngine engine;
        QQuickWindow *window = loadMainWindow(engine, state, "welcome");
        if (!window) return;

        CHECK(window->color() == QColor(QStringLiteral("#1D1C1A")));
        auto *sidebarLogo = findQuickItem(window->contentItem(), "sidebarLogo");
        auto *welcomeLogo = findQuickItem(window->contentItem(), "welcomeHeroLogo");
        CHECK(sidebarLogo != nullptr);
        CHECK(welcomeLogo != nullptr);
        if (sidebarLogo) {
            CHECK(sidebarLogo->isVisible());
            CHECK(sidebarLogo->property("pathCount").toInt() == 8);
            CHECK(sidebarLogo->width() > 120.0);
            CHECK(sidebarLogo->height() >= 18.0);
        }
        if (welcomeLogo) {
            CHECK(welcomeLogo->isVisible());
            CHECK(welcomeLogo->property("pathCount").toInt() == 8);
            CHECK(welcomeLogo->width() > 180.0);
            CHECK(welcomeLogo->height() >= 28.0);
        }
        auto *welcomeTagline = findQuickItem(window->contentItem(), "welcomeHeroTagline");
        CHECK(welcomeTagline != nullptr);
        if (welcomeTagline) {
            CHECK(welcomeTagline->isVisible());
            CHECK(welcomeTagline->property("text").toString() ==
                  QStringLiteral("All the apps. Yours to shape."));
        }
    }

    // Verify Complete screen features the official ReproOS hero wordmark.
    {
        InstallerState state;
        state.setDryRun(true);
        QQmlApplicationEngine engine;
        QQuickWindow *window = loadMainWindow(engine, state, "finished");
        if (!window) return;

        auto *finishedLogo = findQuickItem(window->contentItem(), "finishedHeroLogo");
        CHECK(finishedLogo != nullptr);
        if (finishedLogo) {
            CHECK(finishedLogo->isVisible());
            CHECK(finishedLogo->property("pathCount").toInt() == 8);
            CHECK(finishedLogo->width() > 140.0);
            CHECK(finishedLogo->height() >= 22.0);
        }
    }
}

} // namespace

int main(int argc, char *argv[]) {
    if (qEnvironmentVariableIsEmpty("QML_DISABLE_DISK_CACHE")) {
        qputenv("QML_DISABLE_DISK_CACHE", "1");
    }
    if (qEnvironmentVariableIsEmpty("QT_QUICK_CONTROLS_STYLE")) {
        qputenv("QT_QUICK_CONTROLS_STYLE", "Basic");
    }
    QGuiApplication app(argc, argv);
    g_brandFonts = registerBrandFonts();
    app.setFont(QFont(g_brandFonts.body));

    testPasswordValidationGating();
    testDiskGuardAndAmberKicker();
    testInstallCompletionStateAndBackDisabled();
    testPreviewStepDelayMsPacing();
    testSidebarCompletedCheckmarks();
    testBrandLogoAndTypography();

    if (g_failures > 0) {
        std::fprintf(stderr, "reproos-installer-tests: %d failure(s)\n", g_failures);
        return 1;
    }
    std::printf("reproos-installer-tests: PASS (6 suites)\n");
    return 0;
}
