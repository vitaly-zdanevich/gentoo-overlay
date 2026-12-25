#!/usr/bin/env python3
# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

'''Append a file to a file inside an asar archive, in place.

The new content of that file goes to the end of the archive, and its entry
in the header points there: the other files keep their offsets.
'''

import hashlib
import json
import os
import struct
import sys


def integrity(data, block_size):
	return {
		'algorithm': 'SHA256',
		'hash': hashlib.sha256(data).hexdigest(),
		'blockSize': block_size,
		'blocks': [
			hashlib.sha256(data[i:i + block_size]).hexdigest()
			for i in range(0, max(len(data), 1), block_size)
		],
	}


def main(archive, inner_path, addition):
	with open(archive, 'rb') as f:
		blob = f.read()

	# a pickle of the header size, then a pickle of the header JSON string
	size_pickle, header_size, header_pickle, json_len = struct.unpack_from('<4I', blob)
	if size_pickle != 4 or header_pickle != header_size - 4:
		sys.exit(f'{archive}: not an asar archive')
	header = json.loads(blob[16:16 + json_len])
	data = blob[8 + header_size:]

	entry = header
	for name in inner_path.split('/'):
		entry = entry['files'][name]
	if 'offset' not in entry:
		sys.exit(f'{archive}: {inner_path} is not a packed file')

	start = int(entry['offset'])
	with open(addition, 'rb') as f:
		content = data[start:start + entry['size']] + b'\n' + f.read()

	entry['offset'] = str(len(data))
	entry['size'] = len(content)
	if 'integrity' in entry:
		entry['integrity'] = integrity(content, entry['integrity']['blockSize'])

	header_json = json.dumps(header, separators=(',', ':')).encode()
	padding = -len(header_json) % 4
	header_pickle = struct.pack('<2I', 4 + len(header_json) + padding, len(header_json)) + header_json + b'\0' * padding

	with open(f'{archive}.tmp', 'wb') as f:
		f.write(struct.pack('<2I', 4, len(header_pickle)))
		f.write(header_pickle)
		f.write(data)
		f.write(content)
	os.replace(f'{archive}.tmp', archive)


if __name__ == '__main__':
	if len(sys.argv) != 4:
		sys.exit(f'usage: {sys.argv[0]} <archive.asar> <path/in/archive> <file to append>')
	main(*sys.argv[1:])
