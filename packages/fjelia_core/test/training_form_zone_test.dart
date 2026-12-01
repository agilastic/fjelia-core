import 'package:fjelia_core/services/training_form.dart';
import 'package:test/test.dart';

void main() {
  test('form zones in percent of fitness', () {
    expect(FormZone.of(30), FormZone.transition);
    expect(FormZone.of(25), FormZone.fresh);
    expect(FormZone.of(0), FormZone.grey);
    expect(FormZone.of(-10), FormZone.optimal);
    expect(FormZone.of(-31), FormZone.highRisk);
    FormPoint p(double ctl, double atl) =>
        FormPoint(date: DateTime(2026), ctl: ctl, atl: atl, load: 0);
    expect(formPercent(p(80, 60)), 25);
    expect(formPercent(p(0.5, 3)), isNull);
  });
}
