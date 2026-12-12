import 'package:fjelia_core/services/source_priority.dart';
import 'package:test/test.dart';

void main() {
  const order = ['a', 'x', 'b', 'y', 'c', 'z'];
  const shown = ['a', 'b', 'c'];

  test('a shown source moves among the shown ones; the rest keep order', () {
    // c to the top.
    expect(moveAmongShown(order, shown, 2, 0), ['c', 'a', 'x', 'b', 'y', 'z']);
    // a to the end, after c.
    expect(moveAmongShown(order, shown, 0, 2), ['x', 'b', 'y', 'c', 'a', 'z']);
    // b before a.
    expect(moveAmongShown(order, shown, 1, 0), ['b', 'a', 'x', 'y', 'c', 'z']);
    // Unmoved.
    expect(moveAmongShown(order, shown, 1, 1), order);
  });

  test('the strap leads every group by default', () {
    for (final list in defaultSourcePriorities.values) {
      expect(list.first, 'whoop');
    }
  });
}
