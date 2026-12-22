# Temporary: applies one way of keeping the window closed at login. Usage: variant.py <name>
import sys
p = 'Sources/Skyline/App/SkylineApp.swift'
t = open(p).read()
def sub(a, b):
    global t
    assert t.count(a) == 1, (a, t.count(a))
    t = t.replace(a, b)
SETTINGS = '''        // There is no MenuBarExtra on purpose. MenuBarController owns the menu bar icon and its dropdown.
        Settings {
            SettingsView()
                .environment(store)
        }
'''
v = sys.argv[1]
if v == 'untitled':
    sub('    func applicationShouldHandleReopen(', '    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }\n\n    func applicationShouldHandleReopen(')
if v == 'extra':
    sub(SETTINGS, '        MenuBarExtra(isInserted: .constant(false)) { EmptyView() } label: { EmptyView() }\n\n' + SETTINGS)
if v == 'first':
    sub('\n' + SETTINGS, '')
    sub('        Window("Skyline", id: SceneID.main) {', SETTINGS + '\n        Window("Skyline", id: SceneID.main) {')
if v == 'policy':
    sub('            // "Show in Dock" off → menu-bar-only app from launch (T10).\n            DockIcon.apply()\n', '            NSApp.setActivationPolicy(.accessory)\n')
    sub('            if decision.opensWindow { SlimLaunchRuntime.openMainWindowForLaunch() }\n',
        '            if decision.opensWindow { SlimLaunchRuntime.openMainWindowForLaunch() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { DockIcon.apply() } } }\n')
open(p, 'w').write(t)
print('applied', v)
