// M9.R.18.4 -- InstallerState implementation. The renderSystemNim()
// method synthesises the exact text PRD Sec 3.3 documents from the
// wizard's gathered choices; the Summary screen binds a TextArea to
// the return value so the user sees what gets written verbatim.
//
// M9.R.23.2 / M9.R.23.3 -- adds the disko-emit + install() driver. The
// driver shells out to `repro` (the binary installed by the engine
// pipeline) once per step; the QProcess wrappers serialise stdout +
// stderr into the installLog property the Install screen renders.

#include "installer_state.h"

#include "disk_layouts.h"

#include <QtCore/QCoreApplication>
#include <QtCore/QCryptographicHash>
#include <QtCore/QDateTime>
#include <QtCore/QDir>
#include <QtCore/QFile>
#include <QtCore/QFileInfo>
#include <QtCore/QJsonDocument>
#include <QtCore/QJsonObject>
#include <QtCore/QProcess>
#include <QtCore/QProcessEnvironment>
#include <QtCore/QRandomGenerator>
#include <QtCore/QSaveFile>
#include <QtCore/QTextStream>

InstallerState::InstallerState(QObject *parent) : QObject(parent) {
    m_previewInstallTimer.setSingleShot(true);
    connect(&m_previewInstallTimer, &QTimer::timeout, this,
            &InstallerState::advancePreviewInstallPhase);
}

void InstallerState::setHostname(const QString &v) {
    if (m_hostname == v) return;
    m_hostname = v;
    emit hostnameChanged();
}

void InstallerState::setLocale(const QString &v) {
    if (m_locale == v) return;
    m_locale = v;
    emit localeChanged();
}

void InstallerState::setTimezone(const QString &v) {
    if (m_timezone == v) return;
    m_timezone = v;
    emit timezoneChanged();
}

void InstallerState::setKeymap(const QString &v) {
    if (m_keymap == v) return;
    m_keymap = v;
    emit keymapChanged();
}

void InstallerState::setUsername(const QString &v) {
    if (m_username == v) return;
    m_username = v;
    emit usernameChanged();
}

void InstallerState::setFullName(const QString &v) {
    if (m_fullName == v) return;
    m_fullName = v;
    emit fullNameChanged();
}

void InstallerState::setPassword(const QString &v) {
    if (m_password == v) return;
    m_password = v;
    m_passwordHash.clear();
    emit passwordChanged();
    emit passwordValidationChanged();
}

void InstallerState::setPasswordConfirmation(const QString &v) {
    if (m_passwordConfirmation == v) return;
    m_passwordConfirmation = v;
    emit passwordConfirmationChanged();
    emit passwordValidationChanged();
}

void InstallerState::setIsAdmin(bool v) {
    if (m_isAdmin == v) return;
    m_isAdmin = v;
    emit isAdminChanged();
}

void InstallerState::setDesktopKind(const QString &v) {
    if (m_desktopKind == v) return;
    m_desktopKind = v;
    emit desktopKindChanged();
}

void InstallerState::setActiveActivities(const QStringList &v) {
    if (m_activeActivities == v) return;
    m_activeActivities = v;
    emit activeActivitiesChanged();
}

void InstallerState::setActivitiesTomlPath(const QString &v) {
    if (m_activitiesTomlPath == v) return;
    m_activitiesTomlPath = v;
    emit activitiesTomlPathChanged();
}

void InstallerState::setDryRun(bool v) {
    if (m_dryRun == v) return;
    m_dryRun = v;
    emit dryRunChanged();
}

void InstallerState::setPreviewStepDelayMs(int ms) {
    const int clamped = ms < 0 ? 0 : ms;
    if (m_previewStepDelayMs == clamped) return;
    m_previewStepDelayMs = clamped;
    emit previewStepDelayMsChanged();
}

void InstallerState::setTargetDevice(const QString &v) {
    if (m_targetDevice == v) return;
    m_targetDevice = v;
    emit targetDeviceChanged();
}

QString InstallerState::effectiveTargetDevice() const {
    // One place decides what "no disk chosen yet" renders as, because
    // every document that names the device has to name the same one.
    return m_targetDevice.isEmpty() ? QStringLiteral("/dev/vda")
                                    : m_targetDevice;
}

void InstallerState::setDiskLayout(const QString &v) {
    if (m_diskLayout == v) return;
    m_diskLayout = v;
    emit diskLayoutChanged();
}

QStringList InstallerState::registeredDiskLayouts() const {
    QStringList names;
    for (const reproos::DiskLayoutInfo &preset : reproos::diskLayoutPresets())
        names << QString::fromStdString(preset.name);
    return names;
}

QStringList InstallerState::installableDiskLayouts() const {
    QStringList names;
    for (const reproos::DiskLayoutInfo &preset : reproos::diskLayoutPresets()) {
        if (preset.buildable)
            names << QString::fromStdString(preset.name);
    }
    return names;
}

QString InstallerState::diskLayoutRefusal(const QString &name) const {
    return QString::fromStdString(reproos::validateDiskLayout(
        name.toStdString(), m_espSizeMib, m_diskSizeGb));
}

void InstallerState::setDiskPassphrase(const QString &v) {
    if (m_diskPassphrase == v) return;
    m_diskPassphrase = v;
    emit diskPassphraseChanged();
}

void InstallerState::setWipeAcknowledged(bool v) {
    if (m_wipeAcknowledged == v) return;
    m_wipeAcknowledged = v;
    emit wipeAcknowledgedChanged();
}

void InstallerState::setAvailableDisks(const QStringList &v) {
    if (m_availableDisks == v) return;
    m_availableDisks = v;
    emit availableDisksChanged();
}

void InstallerState::toggleActivity(const QString &name) {
    if (m_activeActivities.contains(name)) {
        m_activeActivities.removeAll(name);
    } else {
        m_activeActivities.append(name);
        m_activeActivities.sort();
    }
    emit activeActivitiesChanged();
}

bool InstallerState::hasActivity(const QString &name) const {
    return m_activeActivities.contains(name);
}

// Maps PRD Sec 3.1 desktop choice to the activity-shape `dkPlasma` /
// `dkGnome` / `dkSway` / `dkHyprland` variant kinds the
// ReproOS-Configuration-Architecture document defines.
static QString desktopKindToVariant(const QString &kind) {
    if (kind == "plasma") return "dkPlasma";
    if (kind == "gnome") return "dkGnome";
    if (kind == "sway") return "dkSway";
    if (kind == "hyprland") return "dkHyprland";
    return "dkPlasma";
}

QString InstallerState::renderSystemNim() const {
    // Render the user-facing system.nim per PRD Sec 3.3. The format is
    // pinned by ReproOS-Configuration-Architecture; the
    // `import repro_profile` + `system "<name>":` header is canonical.
    QString out;
    QTextStream s(&out);
    s << "# /etc/repro/system.nim --- generated by the ReproOS installer\n";
    s << "import repro_profile\n\n";
    s << "system \"" << m_hostname << "\":\n";
    s << "  imports:\n";
    s << "    \"./hardware.nim\"\n";
    for (const QString &act : m_activeActivities) {
        s << "    \"modules/activities/" << act << ".nim\"\n";
    }
    s << "    \"modules/de/" << m_desktopKind << ".nim\"\n";
    s << "    \"modules/networking/networkmanager.nim\"\n\n";
    s << "  config:\n";
    s << "    hostname: string = \"" << m_hostname << "\"\n";
    s << "    timezone: string = \"" << m_timezone << "\"\n";
    s << "    locale: string = \"" << m_locale << "\"\n";
    s << "    keymap: string = \"" << m_keymap << "\"\n";
    s << "    activeAtBoot: DesktopKind = " << desktopKindToVariant(m_desktopKind) << "\n";
    s << "    defaultUser: string = \"" << m_username << "\"\n\n";
    s << "  users:\n";
    s << "    \"" << m_username << "\":\n";
    s << "      fullName: \"" << m_fullName << "\"\n";
    s << "      groups: @[";
    s << "\"audio\", \"video\", \"networkmanager\"";
    if (m_isAdmin) s << ", \"wheel\"";
    s << "]\n";
    s << "      homeIntent: import \"./home.nim\"\n";
    return out;
}

static QString tomlQuoted(const QString &value) {
    QString escaped = value;
    escaped.replace('\\', "\\\\");
    escaped.replace('"', "\\\"");
    escaped.replace('\n', "\\n");
    return QStringLiteral("\"") + escaped + QStringLiteral("\"");
}

static QString tomlStringArray(const QStringList &values) {
    QStringList quoted;
    for (const QString &value : values)
        quoted.append(tomlQuoted(value));
    return QStringLiteral("[") + quoted.join(", ") + QStringLiteral("]");
}

QString InstallerState::ensurePasswordHash(QString *error) {
    if (!m_passwordHash.isEmpty())
        return m_passwordHash;
    if (m_password.isEmpty()) {
        if (error)
            *error = "a password or password_hash is required";
        return {};
    }

    static const char saltAlphabet[] =
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789./";
    QString salt;
    for (int i = 0; i < 16; ++i) {
        const auto index = QRandomGenerator::system()->bounded(
            static_cast<quint32>(sizeof(saltAlphabet) - 1));
        salt.append(saltAlphabet[index]);
    }

    const QString program = qEnvironmentVariable(
        "REPRO_OPENSSL_BINARY", "openssl");
    QProcess process;
    process.setProcessChannelMode(QProcess::MergedChannels);
    process.start(program, {"passwd", "-6", "-salt", salt, "-stdin"});
    if (!process.waitForStarted(5000)) {
        if (error)
            *error = QString("cannot start %1: %2")
                .arg(program, process.errorString());
        return {};
    }
    process.write(m_password.toUtf8());
    process.write("\n");
    process.closeWriteChannel();
    if (!process.waitForFinished(30000) || process.exitCode() != 0) {
        if (error)
            *error = QString("password hashing failed: %1")
                .arg(QString::fromUtf8(process.readAll()).trimmed());
        return {};
    }
    m_passwordHash = QString::fromUtf8(process.readAll()).trimmed();
    if (!m_passwordHash.startsWith("$6$")) {
        if (error)
            *error = "password hashing returned an unexpected format";
        m_passwordHash.clear();
    }
    return m_passwordHash;
}

QString InstallerState::renderAutoConfigToml() {
    QString hash;
    if (m_schemaVersion == 1) {
        QString hashError;
        hash = ensurePasswordHash(&hashError);
        if (hash.isEmpty())
            return {};
    }

    QString out;
    QTextStream s(&out);
    s << "# ReproOS unattended installation configuration\n";
    s << "schema_version = " << m_schemaVersion << "\n";
    s << "hostname = " << tomlQuoted(m_hostname) << "\n\n";
    s << "[regional]\n";
    s << "locale = " << tomlQuoted(m_locale) << "\n";
    s << "timezone = " << tomlQuoted(m_timezone) << "\n";
    s << "keymap = " << tomlQuoted(m_keymap) << "\n\n";
    s << "[user]\n";
    s << "name = " << tomlQuoted(m_username) << "\n";
    s << "full_name = " << tomlQuoted(m_fullName) << "\n";
    if (m_schemaVersion == 1)
        s << "password_hash = " << tomlQuoted(hash) << "\n";
    else
        s << "locked = true\n";
    QStringList groups = {"audio", "video", "networkmanager"};
    if (m_isAdmin)
        groups.prepend("wheel");
    s << "groups = " << tomlStringArray(groups) << "\n";
    s << "shell = " << tomlQuoted(m_userShell) << "\n\n";
    if (m_schemaVersion == 2) {
        s << "[sudo]\n";
        s << "policy = " << tomlQuoted(m_sudoPolicy) << "\n";
        s << "users = " << tomlStringArray(m_sudoUsers) << "\n\n";
    }
    s << "[disk]\n";
    s << "size_gb = " << m_diskSizeGb << "\n\n";
    s << "[disk.layout]\n";
    // The selected layout, not a literal: an auto-config.toml the
    // wizard emits has to round-trip back through loadAutoConfig, and
    // the image recipe reads this key to decide what it partitions.
    s << "type = " << tomlQuoted(m_diskLayout) << "\n";
    s << "esp_size_mib = " << m_espSizeMib << "\n\n";
    s << "[de]\n";
    s << "default = " << tomlQuoted(m_desktopKind) << "\n\n";
    s << "[network]\n";
    s << "ipv4 = " << tomlQuoted(m_networkIpv4) << "\n\n";
    if (m_schemaVersion == 2) {
        s << "[ssh]\n";
        s << "enabled = " << (m_sshEnabled ? "true" : "false") << "\n";
        s << "permit_root_login = "
          << (m_sshPermitRootLogin ? "true" : "false") << "\n";
        s << "password_authentication = "
          << (m_sshPasswordAuthentication ? "true" : "false") << "\n";
        s << "authorized_keys_source = "
          << tomlQuoted(m_sshAuthorizedKeysSource) << "\n\n";
        s << "[firewall]\n";
        s << "default_policy = " << tomlQuoted(m_firewallDefaultPolicy) << "\n";
        s << "allowed_tcp_ports = [" << m_firewallAllowedTcpPorts.join(", ")
          << "]\n";
        s << "ssh_source_cidrs = "
          << tomlStringArray(m_firewallSshSourceCidrs) << "\n\n";
        s << "[first_boot]\n";
        s << "enrollment = " << tomlQuoted(m_firstBootEnrollment) << "\n";
        s << "enrollment_label = "
          << tomlQuoted(m_firstBootEnrollmentLabel) << "\n\n";
    }
    s << "[activities]\n";
    s << "enabled = " << tomlStringArray(m_activeActivities) << "\n\n";
    s << "[install]\n";
    s << "target_device = " << tomlQuoted(
        effectiveTargetDevice()) << "\n";
    return out;
}

QString InstallerState::renderHomeNim() const {
    QString out;
    QTextStream s(&out);
    s << "# /etc/repro/home.nim --- generated by the ReproOS installer\n";
    s << "import repro_profile\n\n";
    s << "home " << tomlQuoted(m_username) << ":\n";
    s << "  userName: " << tomlQuoted(m_username) << "\n";
    s << "  homeDirectory: " << tomlQuoted("/home/" + m_username) << "\n";
    return out;
}

static QString parseTomlString(QString value) {
    value = value.trimmed();
    if (value.size() >= 2 && value.startsWith('"') && value.endsWith('"')) {
        value = value.mid(1, value.size() - 2);
        value.replace("\\n", "\n");
        value.replace("\\\"", "\"");
        value.replace("\\\\", "\\");
    }
    return value;
}

static QStringList parseTomlArray(QString value) {
    value = value.trimmed();
    if (value.startsWith('[') && value.endsWith(']'))
        value = value.mid(1, value.size() - 2);
    QStringList result;
    for (const QString &entry : value.split(',', Qt::SkipEmptyParts))
        result.append(parseTomlString(entry));
    return result;
}

static bool parseTomlBool(const QString &value, bool *parsed) {
    if (value == "true") {
        *parsed = true;
        return true;
    }
    if (value == "false") {
        *parsed = false;
        return true;
    }
    return false;
}

bool InstallerState::loadAutoConfig(const QString &configPath,
                                    QString *error) {
    QFile file(configPath);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        if (error)
            *error = QString("cannot open %1: %2")
                .arg(configPath, file.errorString());
        return false;
    }

    QString section;
    int lineNumber = 0;
    QTextStream input(&file);
    while (!input.atEnd()) {
        QString line = input.readLine().trimmed();
        ++lineNumber;
        if (line.isEmpty() || line.startsWith('#'))
            continue;
        if (line.startsWith('[') && line.endsWith(']')) {
            section = line.mid(1, line.size() - 2).trimmed();
            continue;
        }
        const int equals = line.indexOf('=');
        if (equals < 1) {
            if (error)
                *error = QString("invalid TOML assignment at line %1")
                    .arg(lineNumber);
            return false;
        }
        const QString key = line.left(equals).trimmed();
        const QString rawValue = line.mid(equals + 1).trimmed();
        const QString qualified = section.isEmpty()
            ? key : section + '.' + key;
        const QString value = parseTomlString(rawValue);

        bool handled = true;
        if (qualified == "schema_version") {
            bool ok = false;
            const int version = value.toInt(&ok);
            if (!ok || (version != 1 && version != 2)) {
                if (error)
                    *error = "unsupported schema_version: " + value;
                return false;
            }
            m_schemaVersion = version;
        } else if (qualified == "hostname") {
            setHostname(value);
        } else if (qualified == "regional.locale") {
            setLocale(value);
        } else if (qualified == "regional.timezone") {
            setTimezone(value);
        } else if (qualified == "regional.keymap") {
            setKeymap(value);
        } else if (qualified == "user.name") {
            setUsername(value);
        } else if (qualified == "user.full_name") {
            setFullName(value);
        } else if (qualified == "user.password_hash") {
            m_password.clear();
            m_passwordConfirmation.clear();
            m_passwordHash = value;
            emit passwordChanged();
            emit passwordConfirmationChanged();
            emit passwordValidationChanged();
        } else if (qualified == "user.locked") {
            if (!parseTomlBool(value, &m_userLocked)) {
                if (error)
                    *error = "user.locked must be a boolean";
                return false;
            }
        } else if (qualified == "user.groups") {
            setIsAdmin(parseTomlArray(rawValue).contains("wheel"));
        } else if (qualified == "user.shell") {
            m_userShell = value;
        } else if (qualified == "sudo.policy") {
            m_sudoPolicy = value;
        } else if (qualified == "sudo.users") {
            m_sudoUsers = parseTomlArray(rawValue);
        } else if (qualified == "disk.size_gb") {
            // Range checking of the three disk keys is deferred to the
            // single registry validator below, so that a request is
            // judged as a whole -- "8 GB is too small" depends on which
            // layout was asked for -- and so that only one place in
            // ReproOS decides what a legal disk layout is. A
            // non-integer is still caught here, because the registry
            // reasons about numbers.
            bool ok = false;
            const int parsed = value.toInt(&ok);
            if (!ok) {
                if (error)
                    *error = "[disk] size_gb must be an integer";
                return false;
            }
            m_diskSizeGb = parsed;
        } else if (qualified == "disk.layout.type") {
            setDiskLayout(value);
        } else if (qualified == "disk.layout.esp_size_mib") {
            bool ok = false;
            const int parsed = value.toInt(&ok);
            if (!ok) {
                if (error)
                    *error =
                        "[disk.layout].esp_size_mib must be an integer";
                return false;
            }
            m_espSizeMib = parsed;
        } else if (qualified == "de.default") {
            if (value != "sway" && value != "gnome") {
                if (error)
                    *error = "this image supports only de.default=sway or de.default=gnome";
                return false;
            }
            setDesktopKind(value);
        } else if (qualified == "network.ipv4") {
            if (value != "dhcp") {
                if (error)
                    *error = "this image supports only network.ipv4=dhcp";
                return false;
            }
            m_networkIpv4 = value;
        } else if (qualified == "ssh.enabled") {
            if (!parseTomlBool(value, &m_sshEnabled)) {
                if (error) *error = "ssh.enabled must be a boolean";
                return false;
            }
        } else if (qualified == "ssh.permit_root_login") {
            if (!parseTomlBool(value, &m_sshPermitRootLogin)) {
                if (error) *error = "ssh.permit_root_login must be a boolean";
                return false;
            }
        } else if (qualified == "ssh.password_authentication") {
            if (!parseTomlBool(value, &m_sshPasswordAuthentication)) {
                if (error) *error = "ssh.password_authentication must be a boolean";
                return false;
            }
        } else if (qualified == "ssh.authorized_keys_source") {
            m_sshAuthorizedKeysSource = value;
        } else if (qualified == "firewall.default_policy") {
            m_firewallDefaultPolicy = value;
        } else if (qualified == "firewall.allowed_tcp_ports") {
            m_firewallAllowedTcpPorts = parseTomlArray(rawValue);
        } else if (qualified == "firewall.ssh_source_cidrs") {
            m_firewallSshSourceCidrs = parseTomlArray(rawValue);
        } else if (qualified == "first_boot.enrollment") {
            m_firstBootEnrollment = value;
        } else if (qualified == "first_boot.enrollment_label") {
            m_firstBootEnrollmentLabel = value;
        } else if (qualified == "activities.enabled") {
            const QStringList activities = parseTomlArray(rawValue);
            if (!activities.isEmpty()) {
                if (error)
                    *error = "activity modules are not available in this image";
                return false;
            }
            setActiveActivities(activities);
        } else if (qualified == "install.target_device") {
            setTargetDevice(value);
        } else {
            handled = false;
        }

        if (!handled) {
            if (error)
                *error = QString("unknown configuration key at line %1: %2")
                    .arg(lineNumber).arg(qualified);
            return false;
        }
    }

    // The disk layout is judged once, by the registry generated from
    // repro/disk_layouts.nim, and the message the operator sees is the
    // registry's own. Before this the installer carried its own
    // `!= "uefi-ext4"` literal and refused before the image recipe's
    // plan-time validator ever ran, so a preset added to the registry
    // was still rejected here -- which is why uefi-attested could not
    // be selected through the installer at all.
    const std::string layoutRefusal = reproos::validateDiskLayout(
        m_diskLayout.toStdString(), m_espSizeMib, m_diskSizeGb);
    if (!layoutRefusal.empty()) {
        if (error) *error = QString::fromStdString(layoutRefusal);
        return false;
    }

    if (m_hostname.isEmpty() || m_username.isEmpty()) {
        if (error)
            *error = "hostname and user.name must not be empty";
        return false;
    }
    if (m_schemaVersion == 1) {
        if (!m_passwordHash.startsWith("$6$")) {
            if (error)
                *error = "user.password_hash must be a SHA-512 crypt hash";
            return false;
        }
    } else {
        if (!m_userLocked || !m_passwordHash.isEmpty()) {
            if (error)
                *error = "schema v2 reusable profiles require user.locked=true and no password_hash";
            return false;
        }
        if (m_sudoPolicy != "passwordless" || !m_sudoUsers.contains(m_username)) {
            if (error)
                *error = "schema v2 requires passwordless sudo for the configured user";
            return false;
        }
        if (!m_sshEnabled || m_sshPermitRootLogin ||
            m_sshPasswordAuthentication ||
            m_sshAuthorizedKeysSource != "instance-enrollment") {
            if (error)
                *error = "schema v2 requires key-only SSH through instance enrollment";
            return false;
        }
        if (m_firewallDefaultPolicy != "deny" ||
            !m_firewallAllowedTcpPorts.contains("22") ||
            m_firewallSshSourceCidrs.isEmpty()) {
            if (error)
                *error = "schema v2 requires deny-by-default firewall rules bounded for SSH";
            return false;
        }
        if (m_firewallSshSourceCidrs.contains("0.0.0.0/0") ||
            m_firewallSshSourceCidrs.contains("::/0")) {
            if (error)
                *error = "schema v2 forbids unbounded SSH source networks";
            return false;
        }
        if (m_firstBootEnrollment != "required" ||
            m_firstBootEnrollmentLabel.isEmpty()) {
            if (error)
                *error = "schema v2 requires first-boot enrollment";
            return false;
        }
    }
    if (m_targetDevice.isEmpty())
        setTargetDevice("/dev/vda");
    setWipeAcknowledged(true);
    return true;
}

bool InstallerState::writeConfigurationArtifacts(const QString &directory,
                                                  QString *error) {
    // The wizard path does not go through loadAutoConfig(), so the
    // registry is consulted here too. Same validator, same message --
    // the point of the registry is that there is only one answer to
    // "is this layout installable", not that it is asked in one place.
    const std::string layoutRefusal = reproos::validateDiskLayout(
        m_diskLayout.toStdString(), m_espSizeMib, m_diskSizeGb);
    if (!layoutRefusal.empty()) {
        if (error) *error = QString::fromStdString(layoutRefusal);
        return false;
    }

    const QString autoConfig = renderAutoConfigToml();
    if (autoConfig.isEmpty()) {
        if (error)
            *error = "cannot render auto-config.toml";
        return false;
    }
    if (!QDir().mkpath(directory)) {
        if (error)
            *error = "cannot create artifact directory: " + directory;
        return false;
    }

    const QList<QPair<QString, QString>> artifacts = {
        {"auto-config.toml", autoConfig},
        {"system.nim", renderSystemNim()},
        {"hardware.nim", renderDiskoNim()},
        {"disko.json", renderDiskoJson()},
        {"home.nim", renderHomeNim()}
    };
    for (const auto &artifact : artifacts) {
        const QString path = QDir(directory).filePath(artifact.first);
        if (!writeFileAtomic(path, artifact.second, error)) {
            return false;
        }
    }
    return true;
}

// The two documents that describe the target disk. Neither is written
// here any more.
//
// They used to be: renderDiskoNim() hand-printed a hardware.nim disko
// block and renderDiskoJson() hand-printed the disko JSON, and both had
// drifted from repro/disk_layouts.nim -- empty labels where the image
// build writes ESP and reproos-root, "noatime" where it writes
// "defaults", no umask=0077 on the ESP, and a device that defaulted to
// /dev/vda regardless. renderDiskoJson()'s own comment claimed its
// output matched repro_profile's emitSystemHardwareJson; it did not,
// and that claim is what is deleted here rather than repaired.
//
// Now both come from the registry, compiled into
// disk_layouts_generated.h by tools/gen_disk_layouts.nim, with the id,
// device and ESP size substituted. Adding a layout is a change to
// repro/disk_layouts.nim and a regeneration; there is nothing here to
// keep in step by hand.
//
// An unregistered layout yields an empty document. Callers never see
// one: loadAutoConfig() refuses through the registry's validator before
// any artifact is emitted, and writeConfigurationArtifacts() refuses
// again for the wizard path, which does not go through loadAutoConfig.

QString InstallerState::renderDiskoNim(const QString &id) const {
    return QString::fromStdString(reproos::renderHardwareNim(
        m_diskLayout.toStdString(), id.toStdString(),
        effectiveTargetDevice().toStdString(), m_espSizeMib));
}

QString InstallerState::renderDiskoJson(const QString &id) const {
    return QString::fromStdString(reproos::renderDiskoDocument(
        m_diskLayout.toStdString(), id.toStdString(),
        effectiveTargetDevice().toStdString(), m_espSizeMib));
}

// ---------------------------------------------------------------------
// M9.R.23.2 -- lsblk-driven disk refresh.
// ---------------------------------------------------------------------

void InstallerState::refreshAvailableDisks() {
    QStringList disks;
#ifdef Q_OS_LINUX
    QProcess p;
    // -d: skip partitions/holders, -n: no header, -o: chosen columns,
    // -p: print full /dev/* path (we then strip the prefix for the
    // model so the QML side has both forms).
    p.start("lsblk", {"-d", "-n", "-o", "NAME,SIZE,MODEL,VENDOR"});
    if (!p.waitForStarted(2000)) {
        // lsblk missing -- fall back to a single placeholder so the QML
        // doesn't render an empty combo + the user can still see the
        // wizard works end-to-end on test hosts without util-linux.
        disks << "vda 16G QEMU";
        setAvailableDisks(disks);
        return;
    }
    p.waitForFinished(5000);
    const QString out = QString::fromUtf8(p.readAllStandardOutput());
    for (const QString &lineRaw : out.split('\n')) {
        const QString line = lineRaw.trimmed();
        if (line.isEmpty()) continue;
        // Filter loopback + ram devices; users don't want to install
        // onto loop0 or zram by accident.
        if (line.startsWith("loop") || line.startsWith("ram") ||
            line.startsWith("zram") || line.startsWith("sr"))
            continue;
        disks << line;
    }
#else
    // Non-Linux host (the Windows build of the installer is dev-only;
    // PRD Sec 7.1 pins the runtime to the live ISO + Wayland). Emit a
    // placeholder so the QML still works for screenshots.
    disks << "sda 100G Virtual";
    disks << "sdb 500G Virtual";
#endif
    setAvailableDisks(disks);
}

// ---------------------------------------------------------------------
// M9.R.23.3 -- install() orchestration.
// ---------------------------------------------------------------------

void InstallerState::appendLog(const QString &line) {
    const QString stamp = QDateTime::currentDateTimeUtc()
        .toString("yyyy-MM-dd hh:mm:ss");
    const QString stamped = "[" + stamp + "] " + line;
    m_installLog += stamped + "\n";
    emit installLogChanged();
    // M9.R.23.5 -- when running headless (no QML engine, e.g. via
    // --automated CONFIG_TOML or any caller that didn't bind a Qml
    // engine to installerState), mirror the line to stderr so the
    // operator sees the same trace the GUI would show. The GUI path
    // ignores this duplicate; QML binds to installLogChanged and
    // re-reads installLog every time.
    QTextStream(stderr) << stamped << '\n';
}

void InstallerState::setInstallStatus(const QString &s) {
    if (m_installStatus == s) return;
    m_installStatus = s;
    emit installStatusChanged();
}

void InstallerState::setInstallProgress(qreal v) {
    if (qFuzzyCompare(m_installProgress, v)) return;
    m_installProgress = v;
    emit installProgressChanged();
}

void InstallerState::setInstallRunning(bool v) {
    if (m_installRunning == v) return;
    m_installRunning = v;
    emit installRunningChanged();
}

bool InstallerState::dryRunDestructive() const {
    const QByteArray v =
        qgetenv("REPRO_DISK_DRY_RUN");
    return m_dryRun || (!v.isEmpty() && v != "0");
}

// Locate the `repro` binary. The live ISO ships it at /usr/bin/repro;
// during dev we honour CT_REPRO_BINARY for an override path.
static QString reproBinary() {
    const QByteArray env = qgetenv("CT_REPRO_BINARY");
    if (!env.isEmpty()) return QString::fromUtf8(env);
    if (QFileInfo::exists("/usr/bin/repro")) return "/usr/bin/repro";
    // Fall back to PATH lookup -- QProcess does this automatically when
    // the program string has no directory separator.
    return "repro";
}

int InstallerState::runReproSubcommand(const QStringList &args,
                                        int timeoutMs) {
    QProcess p;
    p.setProcessChannelMode(QProcess::MergedChannels);
    const QString bin = reproBinary();
    appendLog(QString("$ %1 %2").arg(bin, args.join(' ')));
    p.start(bin, args);
    if (!p.waitForStarted(5000)) {
        appendLog(QString("spawn failed: %1").arg(p.errorString()));
        return -1;
    }
    if (!p.waitForFinished(timeoutMs)) {
        p.kill();
        appendLog(QString("timeout after %1ms").arg(timeoutMs));
        return -2;
    }
    const QString output = QString::fromUtf8(p.readAllStandardOutput());
    for (const QString &line : output.split('\n')) {
        if (!line.isEmpty()) appendLog("  " + line);
    }
    return p.exitCode();
}

bool InstallerState::runReproHardwareProbe(const QString &outputPath) {
    // `repro hardware probe --output <path> --regenerate` writes the
    // probed hardware.nim. The wizard later overlays the disko block on
    // top by composing the rendered text directly.
    if (dryRunDestructive()) {
        appendLog(QString("[dry-run] would probe hardware into %1")
                  .arg(outputPath));
        return true;
    }
    QStringList args = {"hardware", "probe", "--output", outputPath,
                        "--regenerate"};
    return runReproSubcommand(args) == 0;
}

bool InstallerState::runReproDiskApply() {
    if (dryRunDestructive()) {
        appendLog("[dry-run] would shell out to `repro disk apply "
                  "--confirm`");
        return true;
    }
    // The wizard writes the disko block to a temp file, then runs
    // `repro disk apply <tmp> --confirm`. The temp file lives under
    // /tmp/repro-installer-<pid>/ + is cleaned up by the OS reboot.
    const QString tmpDir = QString("/tmp/repro-installer-%1")
        .arg(QCoreApplication::applicationPid());
    QDir().mkpath(tmpDir);
    // M9.R.24.2 -- write the JSON form so `repro disk apply` skips
    // the `nim r` compile step (the live ISO doesn't bundle Nim).
    const QString diskoPath = tmpDir + "/disko.json";
    writeFileAtomic(diskoPath, renderDiskoJson());
    QStringList args = {"disk", "apply", diskoPath, "--confirm"};
    if (!m_targetDevice.isEmpty()) {
        args << "--device" << m_targetDevice;
    }
    return runReproSubcommand(args, 600000) == 0;
}

bool InstallerState::runReproDiskMount(const QString &mountPoint) {
    if (dryRunDestructive()) {
        appendLog(QString("[dry-run] would mount disko layout at %1")
                  .arg(mountPoint));
        return true;
    }
    const QString tmpDir = QString("/tmp/repro-installer-%1")
        .arg(QCoreApplication::applicationPid());
    const QString diskoPath = tmpDir + "/disko.json";
    if (!QFileInfo::exists(diskoPath)) {
        writeFileAtomic(diskoPath, renderDiskoJson());
    }
    QStringList args = {"disk", "mount", diskoPath, "--target", mountPoint,
                        "--confirm"};
    return runReproSubcommand(args) == 0;
}

bool InstallerState::runReproDiskUnmount(const QString &mountPoint) {
    if (dryRunDestructive()) {
        appendLog(QString("[dry-run] would unmount %1").arg(mountPoint));
        return true;
    }
    const QString tmpDir = QString("/tmp/repro-installer-%1")
        .arg(QCoreApplication::applicationPid());
    const QString diskoPath = tmpDir + "/disko.json";
    QStringList args = {"disk", "unmount", diskoPath, "--target",
                        mountPoint};
    return runReproSubcommand(args) == 0;
}

bool InstallerState::runReproSystemApply(const QString &target) {
    if (dryRunDestructive()) {
        appendLog(QString("[dry-run] would run `repro infra install-root "
                          "--target %1 --device %2`")
                  .arg(target,
                       effectiveTargetDevice()));
        return true;
    }
    // M9.R.41: install-time root-mirror.  The previous
    // ``runReproSystemApply`` path called ``repro infra apply
    // --target`` which the dispatcher never accepted (apply is a
    // system-profile reconciliation, not a root-mirror); the
    // ``runMinimalBootstrap`` fallback only copied kernel + initrd +
    // GRUB and left the rest of /mnt empty.  ``repro infra
    // install-root`` is the install-time analogue: rsync -aHAX the
    // live root onto /mnt, generate fstab from the disko spec Phase
    // 4 supplied as JSON, then install GRUB
    // + write the target-side grub.cfg.  See M9.R.41.1 commit body.
    const QString grubDevice = effectiveTargetDevice();
    const QString hn = m_hostname.isEmpty()
        ? QStringLiteral("reproos-vm") : m_hostname;
    // M9.R.41: point install-root at the JSON form of the disko spec
    // the Phase 2 disk-apply step already wrote to /tmp/repro-
    // installer-<pid>/disko.json (via writeFileAtomic +
    // renderDiskoJson). A target /etc/repro/hardware.nim file would be Nim
    // source; loading it via `loadDiskoFromSource`
    // requires ``nim r`` which is NOT bundled on the live ISO (the
    // M9.R.24.2 commit body documented this), so we pass --disko
    // explicitly at the JSON path.
    const QString tmpDir = QString("/tmp/repro-installer-%1")
        .arg(QCoreApplication::applicationPid());
    const QString diskoJson = tmpDir + "/disko.json";
    if (!QFileInfo::exists(diskoJson)) {
        writeFileAtomic(diskoJson, renderDiskoJson());
    }
    const QString diskInitrd =
        QStringLiteral("/run/live/medium/reproos/disk-initrd.img");
    if (!QFileInfo::exists(diskInitrd)) {
        appendLog("installed-root initramfs is missing: " + diskInitrd);
        return false;
    }
    QStringList args = {"infra", "install-root",
                        "--target", target,
                        "--source", "/",
                        "--device", grubDevice,
                        "--hostname", hn,
                        "--disko", diskoJson,
                        "--initrd", diskInitrd};
    // M9.R.44b: cap bumped from 30 min -> 3 hr.  The original 30 min
    // was sized for an SSD host with KVM passthrough; on the eli-wsl
    // host (Windows -> WSL2 -> QEMU triple-virt, no KVM) Phase 5 rsync
    // runs at ~0.8 MB/s and the from-source live root closure is ~3 GB
    // by M9.R.44, putting the root-mirror wall at 60-90 min. The 30 min cap
    // killed rsync mid-copy in the M9.R.42/M9.R.43/M9.R.44b runs;
    // the installer reported failure while the orphaned rsync child
    // continued silently in the background for another hour.  3 hr
    // covers the slow path with headroom and is still finite enough to
    // surface a genuine wedge.
    return runReproSubcommand(args, 10800000) == 0;
}

bool InstallerState::writeFileAtomic(const QString &path,
                                     const QString &text,
                                     QString *error) {
    const QFileInfo fi(path);
    if (!QDir().mkpath(fi.absolutePath())) {
        const QString message = "cannot create directory: " + fi.absolutePath();
        if (error)
            *error = message;
        appendLog(message);
        return false;
    }
    QSaveFile f(path);
    if (!f.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        const QString message = QString("write %1 failed: %2")
            .arg(path, f.errorString());
        if (error)
            *error = message;
        appendLog(message);
        return false;
    }
    const QByteArray bytes = text.toUtf8();
    if (f.write(bytes) != bytes.size()) {
        const QString message = QString("write %1 failed: %2")
            .arg(path, f.errorString());
        if (error)
            *error = message;
        appendLog(message);
        f.cancelWriting();
        return false;
    }
    if (!f.commit()) {
        const QString message = QString("commit %1 failed: %2")
            .arg(path, f.errorString());
        if (error)
            *error = message;
        appendLog(message);
        return false;
    }
    appendLog(QString("wrote %1 (%2 bytes)").arg(path)
              .arg(bytes.size()));
    return true;
}

// M9.R.41: ``runMinimalBootstrap`` is DELETED.  The previous M9.R.24
// stub fell through to a kernel+initrd+GRUB-only path when ``repro
// infra apply --target`` failed (which it always did — the subcommand
// never accepted --target).  ``repro infra install-root`` is the real
// implementation; on failure the installer now aborts with an explicit
// error rather than silently producing an unbootable disk.

void InstallerState::install() {
    if (m_installRunning) {
        appendLog("install() called while already running -- ignored");
        return;
    }
    setInstallRunning(true);
    m_installLog.clear();
    emit installLogChanged();
    setInstallProgress(0.0);
    setInstallStatus("Starting install");

    const QString workDirectory = QString("/tmp/repro-installer-%1")
        .arg(QCoreApplication::applicationPid());
    QString artifactError;
    if (!writeConfigurationArtifacts(workDirectory + "/configuration",
                                     &artifactError)) {
        appendLog("configuration generation failed: " + artifactError);
        setInstallRunning(false);
        emit installFailed("configuration generation failed");
        return;
    }

    const QString target = QStringLiteral("/mnt");
    const QString sysNimPath = target + "/etc/repro/system.nim";
    const QString hwNimPath = target + "/etc/repro/hardware.nim";
    const QString probeOutput = QString("/tmp/repro-installer-%1/probed-hardware.nim")
        .arg(QCoreApplication::applicationPid());

    if (dryRunDestructive() && m_previewStepDelayMs > 0) {
        m_previewInstallTimer.stop();
        m_previewInstallTarget = target;
        m_previewProbeOutput = probeOutput;
        m_previewInstallPhase = 1;
        advancePreviewInstallPhase();
        return;
    }

    appendLog("Phase 1: probing hardware...");
    setInstallStatus("Probing target hardware");
    setInstallProgress(0.1);
    if (!runReproHardwareProbe(probeOutput)) {
        appendLog("hardware probe failed");
        setInstallRunning(false);
        emit installFailed("hardware probe failed");
        return;
    }

    appendLog("Phase 2: applying disk layout...");
    setInstallStatus("Applying disk layout");
    setInstallProgress(0.3);
    if (!runReproDiskApply()) {
        appendLog("disk apply failed");
        setInstallRunning(false);
        emit installFailed("disk apply failed");
        return;
    }

    appendLog("Phase 3: mounting target rootfs at " + target);
    setInstallStatus("Mounting target");
    setInstallProgress(0.45);
    if (!runReproDiskMount(target)) {
        appendLog("disk mount failed");
        setInstallRunning(false);
        emit installFailed("disk mount failed");
        return;
    }

    appendLog("Phase 4: applying system profile...");
    setInstallStatus("Applying system profile");
    setInstallProgress(0.6);
    if (!runReproSystemApply(target)) {
        // M9.R.41: ``repro infra install-root`` failed.  This is now
        // a hard error — the earlier stub's "minimal bootstrap"
        // fallback intentionally left the installed disk without a
        // real rootfs, so neither booting the installed system nor a
        // desktop smoke test could succeed. Phase 4 is the SOURCE OF
        // TRUTH for the installed system's contents; a failure means
        // the install is broken and the user must investigate, not
        // silently proceed with a half-formed system.
        appendLog("Phase 4 FAILED: `repro infra install-root` did "
                  "not complete; aborting install (the previous "
                  "M9.R.24 minimal-bootstrap fallback is removed in "
                  "M9.R.41 — a failed install must surface, not "
                  "silently produce an unbootable disk).");
        runReproDiskUnmount(target);
        setInstallRunning(false);
        emit installFailed("system root-mirror failed");
        return;
    }

    // install-root mirrors the live root onto the target, so durable machine
    // configuration must be written afterwards. Writing it before the mirror
    // lets the live image's generic files overwrite the user's selections.
    appendLog("Phase 5: writing durable ReproOS configuration and receipt");
    setInstallStatus("Writing system configuration");
    setInstallProgress(0.85);
    if (!dryRunDestructive()) {
        if (!writeConfigurationArtifacts(target + "/etc/repro",
                                         &artifactError)) {
            appendLog("configuration write failed: " + artifactError);
            runReproDiskUnmount(target);
            setInstallRunning(false);
            emit installFailed("configuration write failed");
            return;
        }

        const QByteArray generation = QCryptographicHash::hash(
            renderAutoConfigToml().toUtf8(), QCryptographicHash::Sha256).toHex();
        const QString generationText = QString::fromLatin1(generation) + "\n";
        const QString installSource = QStringLiteral("unattended-installer\n");
        if (!writeFileAtomic(target + "/etc/repro/generation",
                             generationText, &artifactError) ||
            !writeFileAtomic(target + "/var/lib/reproos/install-source",
                             installSource, &artifactError)) {
            appendLog("installation identity write failed: " + artifactError);
            runReproDiskUnmount(target);
            setInstallRunning(false);
            emit installFailed("installation identity write failed");
            return;
        }

        // The live medium logs root in without a password on tty1 and on the
        // serial console. install-root mirrors those drop-ins onto the
        // target; an installed system (and a cloud image, whose serial
        // console a provider exposes) must not keep them.
        for (const char *dropIn : {
                 "/etc/systemd/system/getty@tty1.service.d/autologin.conf",
                 "/etc/systemd/system/serial-getty@ttyS0.service.d/autologin.conf"}) {
            QFile file(target + QString::fromLatin1(dropIn));
            if (file.exists() && !file.remove()) {
                appendLog("could not remove live root autologin " +
                          file.fileName() + ": " + file.errorString());
                runReproDiskUnmount(target);
                setInstallRunning(false);
                emit installFailed("live root autologin removal failed");
                return;
            }
        }

        QJsonObject receipt;
        receipt.insert("schema_version", 1);
        receipt.insert("configuration_generation",
                       QString::fromLatin1(generation));
        receipt.insert("install_source", "unattended-installer");
        receipt.insert("target_device", effectiveTargetDevice());
        const QString receiptText = QString::fromUtf8(
            QJsonDocument(receipt).toJson(QJsonDocument::Indented));
        if (!writeFileAtomic(
                target + "/var/lib/reproos/installation-receipt.json",
                receiptText, &artifactError)) {
            appendLog("installation receipt write failed: " + artifactError);
            runReproDiskUnmount(target);
            setInstallRunning(false);
            emit installFailed("installation receipt write failed");
            return;
        }
    } else {
        appendLog(QString("[dry-run] would write %1").arg(sysNimPath));
        appendLog(QString("[dry-run] would write %1").arg(hwNimPath));
        appendLog("[dry-run] would write installation generation and receipt");
    }

    appendLog("Phase 6: unmounting target...");
    setInstallStatus("Unmounting");
    setInstallProgress(0.95);
    if (!runReproDiskUnmount(target)) {
        appendLog("target unmount failed");
        setInstallRunning(false);
        emit installFailed("target unmount failed");
        return;
    }

    setInstallProgress(1.0);
    setInstallStatus("Install complete");
    appendLog("install complete");
    setInstallRunning(false);
    emit installComplete();
}

void InstallerState::advancePreviewInstallPhase() {
    const QString &target = m_previewInstallTarget;
    const QString sysNimPath = target + "/etc/repro/system.nim";
    const QString hwNimPath = target + "/etc/repro/hardware.nim";

    switch (m_previewInstallPhase) {
    case 1:
        appendLog("Phase 1: probing hardware...");
        setInstallStatus("Probing target hardware");
        setInstallProgress(0.1);
        runReproHardwareProbe(m_previewProbeOutput);
        break;
    case 2:
        appendLog("Phase 2: applying disk layout...");
        setInstallStatus("Applying disk layout");
        setInstallProgress(0.3);
        runReproDiskApply();
        break;
    case 3:
        appendLog("Phase 3: mounting target rootfs at " + target);
        setInstallStatus("Mounting target");
        setInstallProgress(0.45);
        runReproDiskMount(target);
        break;
    case 4:
        appendLog("Phase 4: applying system profile...");
        setInstallStatus("Applying system profile");
        setInstallProgress(0.6);
        runReproSystemApply(target);
        break;
    case 5:
        appendLog("Phase 5: writing durable ReproOS configuration and receipt");
        setInstallStatus("Writing system configuration");
        setInstallProgress(0.85);
        appendLog(QString("[dry-run] would write %1").arg(sysNimPath));
        appendLog(QString("[dry-run] would write %1").arg(hwNimPath));
        appendLog("[dry-run] would write installation generation and receipt");
        break;
    case 6:
        appendLog("Phase 6: unmounting target...");
        setInstallStatus("Unmounting");
        setInstallProgress(0.95);
        runReproDiskUnmount(target);
        break;
    default:
        setInstallProgress(1.0);
        setInstallStatus("Install complete");
        appendLog("install complete");
        setInstallRunning(false);
        emit installComplete();
        return;
    }

    ++m_previewInstallPhase;
    m_previewInstallTimer.start(m_previewStepDelayMs);
}

// ---------------------------------------------------------------------
// M9.R.23.5 -- automated config loader. Reads a minimal key=value TOML
// (no nested tables -- this is the smoke-harness path) + drives the
// install() sequence directly.
// ---------------------------------------------------------------------

int InstallerState::runAutomatedConfig(const QString &configPath) {
    QString configError;
    if (!loadAutoConfig(configPath, &configError)) {
        appendLog("automated configuration rejected: " + configError);
        return 1;
    }
    // Track failure via a one-shot signal hook so the return code
    // reflects what actually happened. install() runs synchronously
    // because every helper uses QProcess::waitForFinished.
    const int savedPreviewDelay = m_previewStepDelayMs;
    m_previewStepDelayMs = 0;
    bool failed = false;
    QString failureReason;
    auto conn = connect(this, &InstallerState::installFailed, this,
        [&](const QString &reason) {
            failed = true;
            failureReason = reason;
        });
    install();
    m_previewStepDelayMs = savedPreviewDelay;
    disconnect(conn);
    if (failed) {
        QTextStream(stderr) << "install failed: " << failureReason << '\n';
        return 1;
    }
    if (m_installProgress < 1.0) {
        QTextStream(stderr) << "install incomplete (progress=" <<
            m_installProgress << ")\n";
        return 1;
    }
    return 0;
}
