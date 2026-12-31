#!/usr/bin/env bash
# Plants one mistake at a time in the NBD messages. The tests must catch every one.
set -euo pipefail
cd "$(dirname "$0")"
source ../tools/plant-mistakes.sh
file=session.blood

mutant "discard is offered to the guest" \
  'const DISK_FLAGS: u16 = 13' \
  'const DISK_FLAGS: u16 = 45'
mutant "forced writes are not offered" \
  'const DISK_FLAGS: u16 = 13' \
  'const DISK_FLAGS: u16 = 5'
mutant "the forced flag is lost" \
  'fua: flags & 1 == 1' \
  'fua: false'
mutant "a refused write's data is read as the next request" \
  'if command == CMD_WRITE { payload = length }' \
  'if command == CMD_WRITE && offset < export.size { payload = length }'
mutant "a huge write is waited for" \
  'if payload > MAX_PAYLOAD { return ended(.WriteTooLong) }' \
  ''
mutant "a huge option is waited for" \
  'if length.to_u64() > MAX_OPTION { return ended(.OptionTooLong) }' \
  ''
mutant "the block size is not required" \
  'if !wanted.asked_block_size {' \
  'if false {'
mutant "asking for details starts the disk" \
  'mut out) && option == OPT_GO {' \
  'mut out) {'
mutant "writes can go one block past the end" \
  'length > export.size - offset' \
  'length > export.size - offset + BLOCK_SIZE'
mutant "the last block can't be used" \
  'length > export.size - offset' \
  'length >= export.size - offset'
mutant "part of a block is accepted" \
  'if offset % BLOCK_SIZE != 0 || length % BLOCK_SIZE != 0' \
  'if offset % BLOCK_SIZE != 0'
mutant "unknown commands are treated as a flush" \
  'if command != CMD_READ && command != CMD_WRITE { return .Some(Error.Invalid) }' \
  'if command != CMD_READ && command != CMD_WRITE { return .None }'
mutant "unknown flags are ignored" \
  'if flags > 1 { return .Some(Error.Invalid) }' \
  ''
mutant "a finished message is read twice" \
  's.input.consume(used)' \
  's.input.consume(0)'
mutant "extra bytes in an option are ignored" \
  'if r.remaining() > 0 { return .None }' \
  ''
mutant "a wrong disk name is accepted" \
  '!same_bytes(wanted.name, export.name)' \
  'false'

finish
