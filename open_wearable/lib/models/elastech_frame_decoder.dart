/// Decodes the five-byte frames documented for the ElasTech V2.0 receiver.
class ElasTechFrameDecoder {
  final List<int> _pending = [];

  Iterable<List<int>> decode(List<int> chunk) sync* {
    _pending.addAll(chunk);
    var offset = 0;
    while (offset < _pending.length) {
      if (_pending[offset] != 0xfa) {
        offset++;
        continue;
      }
      if (_pending.length - offset < 5) break;
      if (_pending[offset + 4] != 0xaa) {
        offset++;
        continue;
      }
      yield _pending.sublist(offset, offset + 5);
      offset += 5;
    }
    _pending.removeRange(0, offset);
  }
}
