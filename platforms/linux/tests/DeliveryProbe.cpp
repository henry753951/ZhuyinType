#include <QApplication>
#include <QInputMethodEvent>
#include <QEventLoop>
#include <QLineEdit>
#include <QProcess>
#include <QSignalBlocker>
#include <QTimer>
#include <QScreen>
#include <QDir>
#include <QRegularExpression>
#include <iostream>

class Field final : public QLineEdit {
public:
    QString composition;
    int commits = 0;
    int focusTransitions = 0;
protected:
    void focusInEvent(QFocusEvent *event) override { ++focusTransitions; QLineEdit::focusInEvent(event); }
    void focusOutEvent(QFocusEvent *event) override { ++focusTransitions; QLineEdit::focusOutEvent(event); }
    void inputMethodEvent(QInputMethodEvent *event) override {
        composition = event->preeditString();
        if (!event->commitString().isEmpty()) ++commits;
        QLineEdit::inputMethodEvent(event);
    }
};

bool runCommand(const QString &program, const QStringList &args, QByteArray &output) {
        QProcess process;
        QEventLoop loop;
        QObject::connect(&process, &QProcess::finished, &loop, &QEventLoop::quit);
        QObject::connect(&process, &QProcess::errorOccurred, &loop, &QEventLoop::quit);
        process.start(program, args);
        loop.exec();
        output = process.readAllStandardOutput();
        return process.error() == QProcess::UnknownError && process.exitCode() == 0;
}

int main(int argc, char **argv) {
    QApplication app(argc, argv);
    Field field;
    field.setWindowTitle("ZhuyinType delivery probe");
    field.resize(500, 80);
    field.move(200, 160);
    field.show();
    field.activateWindow();
    field.setFocus();
    QByteArray output;
    const auto run = [&output](const QString &program, const QStringList &args) { return runCommand(program, args, output); };
    const bool ibus = qEnvironmentVariableIsSet("ZT_PROBE_IBUS");
    // Under IBus (ibus.sh) one engine serves every field; under Fcitx 5 each has its own state.
    const auto activate = [&] {
        if (ibus) {
            run("ibus", {"engine", "zhuyintype"}); // Fails without setxkbmap, after switching.
            return run("ibus", {"engine"}) && output.trimmed() == "zhuyintype";
        }
        return run("fcitx5-remote", {"-s", "zhuyintype"}) && run("fcitx5-remote", {"-o"});
    };
    const auto type = [&](const QString &text) { return run("xdotool", {"type", "--clearmodifiers", "--delay", "50", text}); };
    const auto key = [&](const QString &name) { return run("xdotool", {"key", "--clearmodifiers", name}); };
    int phase = 0, commitsBeforePassword = 0;
    QString chosenText = QStringLiteral("妳"), knownBeforeOutage;
    int commitsBeforeOutage = 0;
    const auto capture = [&](const QString &name) {
        const auto directory = qEnvironmentVariable("ZT_DELIVERY_CAPTURE_DIR");
        if (directory.isEmpty()) return;
        QDir().mkpath(directory);
        QGuiApplication::primaryScreen()->grabWindow(0).save(QDir(directory).filePath(name + ".png"));
    };
    // The host shows its window from its UI thread, a moment after the key's reply: callers retry until it appears,
    // and only the last attempt reports why it failed.
    int pickAttempts = 0;
    const auto clickCandidate = [&](bool report) {
        if (!run("xdotool", {"search", "--onlyvisible", "--pid", qEnvironmentVariable("ZT_DELIVERY_HOST_PID")})) {
            if (!report) return false;
            std::cerr << "FAIL no visible window of the host; its windows:\n";
            if (run("xdotool", {"search", "--pid", qEnvironmentVariable("ZT_DELIVERY_HOST_PID")}))
                for (const auto &window : QString::fromUtf8(output).trimmed().split('\n'))
                    if (run("xwininfo", {"-id", window}))
                        std::cerr << QString::fromUtf8(output).simplified().toStdString() << '\n';
            return false;
        }
        const auto windows = QString::fromUtf8(output).trimmed().split('\n');
        for (const auto &window : windows) {
            if (!run("xdotool", {"getwindowgeometry", "--shell", window})) continue;
            const auto geometry = QString::fromUtf8(output);
            const auto number = [&](const QString &name) {
                return QRegularExpression("(?:^|\n)" + name + "=(-?[0-9]+)").match(geometry).captured(1).toInt();
            };
            int x = number("X"), y = number("Y");
            const int w = number("WIDTH"), h = number("HEIGHT");
            if (!run("xwininfo", {"-id", window})) return false;
            const auto info = QString::fromUtf8(output);
            const auto absoluteX = QRegularExpression("Absolute upper-left X:\\s+(-?[0-9]+)").match(info);
            const auto absoluteY = QRegularExpression("Absolute upper-left Y:\\s+(-?[0-9]+)").match(info);
            if (!absoluteX.hasMatch() || !absoluteY.hasMatch()) return false;
            x = absoluteX.captured(1).toInt(); y = absoluteY.captured(1).toInt();
            if (w < 100 || h < 50) {
                if (report) std::cerr << "skipped host window " << window.toStdString() << ": " << w << 'x' << h << '\n';
                continue;
            }
            const auto caret = field.mapToGlobal(field.inputMethodQuery(Qt::ImCursorRectangle).toRect().bottomLeft());
            // The window's text lines up with the caret: its inset grows with the app's scale (HiDPI run).
            bool scaled = false;
            const int scale = std::max(1, qEnvironmentVariableIntValue("GPUI_X11_SCALE_FACTOR", &scaled));
            if (std::abs(x - caret.x()) > 40 * scale || std::abs(y - caret.y()) > h + 40 * scale) {
                if (!report) return false;
                std::cerr << "FAIL popup anchor: window=" << x << ',' << y << " caret=" << caret.x() << ',' << caret.y() << '\n';
                return false;
            }
            std::cout << "Candidate window visible at " << x << ',' << y << " size " << w << 'x' << h
                << "; native caret " << caret.x() << ',' << caret.y() << '\n';
            if (!run("xdotool", {"sleep", "0.3"})) return false;
            std::cout << "Before pick: focus=" << field.hasFocus() << " composition units=" << field.composition.size()
                << " focus transitions=" << field.focusTransitions << '\n';
            capture("candidate-window");
            int offset = qEnvironmentVariableIntValue("ZT_PICK_Y_OFFSET");
            if (!offset) offset = h * 65 / 100; // Second row of the two-candidate fixture, above the footer.
            return run("xdotool", {"mousemove", QString::number(x + 70), QString::number(y + offset), "click", "1"});
        }
        if (report) std::cerr << "FAIL no host window large enough for the candidate list\n";
        return false;
    };
    const auto commandFailed = [&] {
        std::cerr << "FAIL xdotool, fcitx5-remote or ibus failed at phase " << phase << ": " << output.toStdString() << '\n';
        app.exit(2);
    };
    const auto unexpected = [&] {
        std::cerr << "FAIL unexpected field state at phase " << phase << " (commits=" << field.commits
                  << ", delivered units=" << field.text().size() << ", preedit units=" << field.composition.size() << ")\n";
        app.exit(3);
    };
    QTimer tick;
    tick.setInterval(100);
    QObject::connect(&tick, &QTimer::timeout, &app, [&] {
        const QSignalBlocker guard(&tick);
        switch (phase) {
        case 0:
            if (!run("xdotool", {"windowfocus", "--sync", QString::number(field.winId())}) ||
                !activate()) { commandFailed(); return; }
            ++phase;
            break;
        case 1: if (!type("su3cl3")) { commandFailed(); return; } ++phase; break;
        case 2:
            if (field.composition != QStringLiteral("你好")) return;
            if (!key("Return")) { commandFailed(); return; }
            ++phase;
            break;
        case 3:
            if (field.text() != QStringLiteral("你好") || !field.composition.isEmpty()) return;
            field.clear();
            phase = 30;
            break;
        case 30:
            if (!type("su3") || !key("Down")) { commandFailed(); return; }
            phase = 4;
            break;
        case 4:
            if (field.composition != QStringLiteral("你")) return;
            if (!clickCandidate(++pickAttempts == 30)) { if (pickAttempts == 30) app.exit(4); return; }
            ++phase;
            break;
        case 5:
            if (qEnvironmentVariableIsSet("ZT_DELIVERY_REAL_DATA")) {
                if (field.composition.isEmpty() || field.composition == QStringLiteral("你")) return;
                chosenText = field.composition;
            } else if (field.composition != chosenText) return;
            if (!field.hasFocus()) { std::cerr << "FAIL popup stole focus\n"; app.exit(4); return; }
            if (!key("Return")) { commandFailed(); return; }
            phase = 50;
            break;
        case 50:
            if (field.text() != chosenText || !field.composition.isEmpty()) return;
            capture("mouse-pick-delivered");
            field.clear();
            phase = 51;
            break;
        case 51:
            if (!type("su3")) { commandFailed(); return; }
            phase = 6;
            break;
        case 6:
            // The previous candidate pick may change the learned default.
            if (field.composition.isEmpty()) return;
            // Qt tells IBus what a field is when it gets the focus: leave it (which puts the composition into it) and
            // come back to a password field.
            if (ibus) { field.clearFocus(); phase = 60; break; }
            commitsBeforePassword = field.commits;
            field.setInputMethodHints(Qt::ImhHiddenText | Qt::ImhSensitiveData | Qt::ImhNoPredictiveText);
            field.setEchoMode(QLineEdit::Password);
            ++phase;
            break;
        case 60:
            if (field.text().isEmpty() || !field.composition.isEmpty()) return;
            field.clear();
            commitsBeforePassword = field.commits;
            field.setInputMethodHints(Qt::ImhHiddenText | Qt::ImhSensitiveData | Qt::ImhNoPredictiveText);
            field.setEchoMode(QLineEdit::Password);
            field.setFocus();
            phase = 7;
            break;
        case 7:
            if (field.commits != commitsBeforePassword) { std::cerr << "FAIL secure transition committed stale text\n"; app.exit(3); return; }
            if (!field.text().isEmpty()) { unexpected(); return; }
            if (!type("su3")) { commandFailed(); return; }
            ++phase;
            break;
        case 8:
            if (field.text() != "su3") return;
            if (field.commits != commitsBeforePassword || !field.composition.isEmpty()) { unexpected(); return; }
            capture("secure-pass-through");
            if (qEnvironmentVariableIsSet("ZT_DELIVERY_PRESERVE_HOST")) {
                std::cout << "PASS installed desktop service: real data, application commit, host candidate window, mouse pick and secure field\n";
                app.exit(0);
                return;
            }
            field.clear();
            if (ibus) field.clearFocus();
            field.setEchoMode(QLineEdit::Normal);
            field.setInputMethodHints(Qt::ImhNone);
            if (ibus) field.setFocus();
            ++phase;
            break;
        case 9:
            if (!type("su3cl3")) { commandFailed(); return; }
            phase = 90;
            break;
        case 90:
            if (field.composition.isEmpty()) return;
            knownBeforeOutage = field.composition;
            commitsBeforeOutage = field.commits;
            if (!run("kill", {"-TERM", qEnvironmentVariable("ZT_DELIVERY_HOST_PID")})) { commandFailed(); return; }
            phase = 91;
            break;
        case 91:
            if (field.text() != knownBeforeOutage || !field.composition.isEmpty()) return;
            if (field.commits != commitsBeforeOutage + 1) { unexpected(); return; }
            if (!type("abc123")) { commandFailed(); return; }
            phase = 10;
            break;
        case 10:
            if (field.text() != knownBeforeOutage + "abc123" || !field.composition.isEmpty()) return;
            if (field.commits != commitsBeforeOutage + 1) { unexpected(); return; }
            std::cout << "PASS real Qt application: composition, commit, visible caret-anchored host candidate window, mouse pick via poll, password, outage composition preservation once and unavailable-host pass-through\n";
            app.exit(0);
            break;
        }
    });
    QTimer::singleShot(20000, &app, [&] {
        capture("failure");
        std::cerr << "FAIL application delivery timed out at phase " << phase
                  << " (focus=" << field.hasFocus() << ", preedit units=" << field.composition.size()
                  << ", delivered units=" << field.text().size() << ", commits=" << field.commits
                  << ", focus transitions=" << field.focusTransitions
                  << ", focus object=" << (QGuiApplication::focusObject() == &field)
                  << ", IM enabled=" << field.inputMethodQuery(Qt::ImEnabled).toBool() << ")\n";
        app.exit(1);
    });
    QTimer::singleShot(500, &tick, qOverload<>(&QTimer::start));
    return app.exec();
}
