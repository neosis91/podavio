import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/ui/fit_range.dart';

void main() {
  test('garde le minimum quand la place suffit', () {
    expect(fitRange(100, 220, 400), 220);
    expect(fitRange(370, 220, 400), 370);
    expect(fitRange(500, 220, 400), 400);
  });

  test('reste dans la place quand elle est sous le minimum', () {
    expect(fitRange(70, 220, 100), 70);
    expect(fitRange(300, 220, 100), 100);
    expect(fitRange(-20, 220, 10), 0);
    expect(fitRange(-40, 1, 0), 0);
    expect(fitRange(80, 56, 20), 20);
  });

  test('l’étagère Continuer accepte une largeur sous 220', () {
    expect(continueColumnWidth(0), 0);
    expect(continueColumnWidth(100), 70);
    expect(continueColumnWidth(400), 370);
  });

  test('le lecteur accepte une hauteur nulle', () {
    expect(playerOpenTravel(height: 0, bottomInset: 80, miniHeight: 56), 0);
    expect(playerCardHeight(progress: 1, span: 0, miniHeight: 56), 0);
    expect(playerCardHeight(progress: 0, span: 800, miniHeight: 56), 56);
  });
}
