"""Rebuild driver for the film-vault test APK (recreated 2026-12-11;
the /tmp copy from the earlier session was wiped with /tmp).

Reads the egress proxy from env, writes a temporary
android/gradle.properties (proxy + -Xmx2g), runs
`flutter build apk --release` in apk-test-work, logs to
/tmp/apk-build.log, then deletes gradle.properties (it contains
proxy credentials and must not be left behind).
"""
import os
import subprocess
import sys
from urllib.parse import urlparse

WORK = os.path.expanduser('~/workspace/work/film-vault/apk-test-work')
FLUTTER = os.path.expanduser('~/workspace/work/flutter350/flutter/bin/flutter')
ANDROID_HOME = os.path.expanduser('~/Android')
JAVA_HOME = os.path.join(ANDROID_HOME, 'jdk17')
GRADLE_HOME = os.path.join(ANDROID_HOME, 'gradle-home')
LOG = '/tmp/apk-build.log'


def main():
    proxy = os.environ.get('HTTPS_PROXY') or os.environ.get('https_proxy') or ''
    u = urlparse(proxy)
    lines = ['org.gradle.jvmargs=-Xmx2g', 'org.gradle.daemon=false']
    if u.hostname:
        lines += [
            f'systemProp.http.proxyHost={u.hostname}',
            f'systemProp.http.proxyPort={u.port or 3128}',
            f'systemProp.https.proxyHost={u.hostname}',
            f'systemProp.https.proxyPort={u.port or 3128}',
            'systemProp.http.nonProxyHosts=localhost|127.0.0.1',
            'systemProp.https.nonProxyHosts=localhost|127.0.0.1',
        ]
        if u.username:
            lines += [
                f'systemProp.http.proxyUser={u.username}',
                f'systemProp.http.proxyPassword={u.password or ""}',
                f'systemProp.https.proxyUser={u.username}',
                f'systemProp.https.proxyPassword={u.password or ""}',
            ]
    props = os.path.join(WORK, 'android', 'gradle.properties')
    with open(props, 'w') as f:
        f.write('\n'.join(lines) + '\n')
    env = dict(os.environ)
    env.update({
        'ANDROID_HOME': ANDROID_HOME,
        'JAVA_HOME': JAVA_HOME,
        'GRADLE_USER_HOME': GRADLE_HOME,
        'PATH': os.path.join(JAVA_HOME, 'bin') + ':' +
                os.path.dirname(FLUTTER) + ':' + env.get('PATH', ''),
    })
    try:
        with open(LOG, 'w') as log:
            r = subprocess.run(
                [FLUTTER, 'build', 'apk', '--release'],
                cwd=WORK, env=env,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                text=True,
            )
            log.write(r.stdout or '')
        print(r.stdout or '')
        print('EXIT', r.returncode)
        return r.returncode
    finally:
        try:
            os.remove(props)
        except FileNotFoundError:
            pass


if __name__ == '__main__':
    sys.exit(main())
