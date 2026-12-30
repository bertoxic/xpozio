import 'sources.dart';
import 'types.dart';

enum CalculationOperation {
  add('+', 'Add'),
  subtract('−', 'Subtract'),
  multiply('×', 'Multiply'),
  divide('÷', 'Divide');

  const CalculationOperation(this.symbol, this.label);
  final String symbol;
  final String label;
}

const calculatorOrigin = 'Xpozio Calculator';
const calculatorAction = 'calculate';
const legacyCalculatorAction = 'calculate_windows';
const calculatorInputLimit = 64;

(BigInt, int) _decimal(String input) {
  final value = input.trim();
  if (value.length > calculatorInputLimit ||
      !RegExp(r'^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$').hasMatch(value)) {
    throw const FormatException('Enter two decimal numbers.');
  }
  final point = value.indexOf('.');
  return (
    BigInt.parse(value.replaceFirst('.', '')),
    point < 0 ? 0 : value.length - point - 1,
  );
}

String _formatDecimal(BigInt value, int scale) {
  final digits = value.abs().toString().padLeft(scale + 1, '0');
  if (scale == 0) return value.toString();
  final point = digits.length - scale;
  final fraction = digits.substring(point).replaceFirst(RegExp(r'0+$'), '');
  return '${value.isNegative ? '-' : ''}${digits.substring(0, point)}'
      '${fraction.isEmpty ? '' : '.$fraction'}';
}

String calculate(String left, CalculationOperation operation, String right) {
  final (a, aScale) = _decimal(left);
  final (b, bScale) = _decimal(right);
  final ten = BigInt.from(10);
  switch (operation) {
    case CalculationOperation.multiply:
      return _formatDecimal(a * b, aScale + bScale);
    case CalculationOperation.divide:
      if (b == BigInt.zero) {
        throw const FormatException('Cannot divide by zero.');
      }
      if (a == BigInt.zero) return '0';
      final numerator = a.abs() * ten.pow(bScale);
      final denominator = b.abs() * ten.pow(aScale);
      final precisionFloor = denominator * ten.pow(15);
      var scale = 16;
      var scaled = numerator * ten.pow(scale);
      while (scaled < precisionFloor) {
        scaled *= ten;
        scale++;
      }
      final rounded = (scaled + denominator ~/ BigInt.two) ~/ denominator;
      return _formatDecimal(
        a.isNegative == b.isNegative ? rounded : -rounded,
        scale,
      );
    case CalculationOperation.add:
    case CalculationOperation.subtract:
      final scale = aScale > bScale ? aScale : bScale;
      final lhs = a * ten.pow(scale - aScale);
      final rhs = b * ten.pow(scale - bScale);
      return _formatDecimal(
        operation == CalculationOperation.add ? lhs + rhs : lhs - rhs,
        scale,
      );
  }
}

SourceInput calculationSource(Json arguments) {
  final left = requiredText(arguments, 'left', max: calculatorInputLimit);
  final right = requiredText(arguments, 'right', max: calculatorInputLimit);
  final name = requiredText(arguments, 'operation', max: 8);
  final operation = CalculationOperation.values
      .where((choice) => choice.name == name)
      .firstOrNull;
  if (operation == null) {
    throw const FormatException('Choose add, subtract, multiply, or divide.');
  }
  final expression = '$left ${operation.symbol} $right';
  return SourceInput(
    'Calculation · $expression',
    calculatorOrigin,
    'desktop',
    '$expression = ${calculate(left, operation, right)}.',
  );
}
