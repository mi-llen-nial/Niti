#!/usr/bin/env python3
"""Choose an installed iPhone; never manufacture or silently download a runtime."""
import json
import subprocess

result = subprocess.run(['xcrun', 'simctl', 'list', 'devices', 'available', '--json'],
                        check=True, capture_output=True, text=True)
devices = [device for group in json.loads(result.stdout)['devices'].values() for device in group
           if device.get('isAvailable') and device['name'].startswith('iPhone')]
booted = [device for device in devices if device['state'] == 'Booted']
if not devices:
    raise SystemExit('No iPhone simulator installed. Add an iOS runtime in Xcode.')
print((booted or devices)[-1]['udid'])
