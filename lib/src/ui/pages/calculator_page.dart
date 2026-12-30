import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/calculator.dart';
import '../design.dart';

class CalculatorPage extends StatefulWidget {
  const CalculatorPage({super.key});

  @override
  State<CalculatorPage> createState() => _CalculatorPageState();
}

class _CalculatorPageState extends State<CalculatorPage> {
  final _left = TextEditingController();
  final _right = TextEditingController();
  final _rightFocus = FocusNode();
  final _history = <({String expression, String result})>[];
  CalculationOperation _operation = CalculationOperation.add;
  String? _result;
  String? _error;

  @override
  void dispose() {
    _left.dispose();
    _right.dispose();
    _rightFocus.dispose();
    super.dispose();
  }

  void _calculate() {
    final left = _left.text.trim();
    final right = _right.text.trim();
    try {
      final result = calculate(left, _operation, right);
      final entry = (
        expression: '$left ${_operation.symbol} $right',
        result: result,
      );
      setState(() {
        _error = null;
        _result = result;
        if (_history.firstOrNull != entry) _history.insert(0, entry);
        if (_history.length > 10) _history.removeLast();
      });
    } on FormatException catch (error) {
      setState(() {
        _result = null;
        _error = error.message;
      });
    }
  }

  void _clear() {
    _left.clear();
    _right.clear();
    setState(() {
      _result = null;
      _error = null;
    });
  }

  void _useResult(String result) {
    _left.text = result;
    _right.clear();
    setState(() {
      _result = null;
      _error = null;
    });
    _rightFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topLeft,
    child: SizedBox(
      width: 760,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const PageTitle('Calculator', 'Calculate with decimal numbers.'),
          const SizedBox(height: 20),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _left,
                  keyboardType: const TextInputType.numberWithOptions(
                    signed: true,
                    decimal: true,
                  ),
                  textInputAction: TextInputAction.next,
                  onSubmitted: (_) => _rightFocus.requestFocus(),
                  decoration: const InputDecoration(labelText: 'First number'),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final operation in CalculationOperation.values)
                      ChoiceChip(
                        label: Text('${operation.symbol}  ${operation.label}'),
                        selected: _operation == operation,
                        onSelected: (_) =>
                            setState(() => _operation = operation),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _right,
                  focusNode: _rightFocus,
                  keyboardType: const TextInputType.numberWithOptions(
                    signed: true,
                    decimal: true,
                  ),
                  onSubmitted: (_) => _calculate(),
                  decoration: const InputDecoration(labelText: 'Second number'),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton(
                      onPressed: _calculate,
                      child: const Text('Calculate'),
                    ),
                    TextButton(onPressed: _clear, child: const Text('Clear')),
                  ],
                ),
                if (_error case final error?) ...[
                  const SizedBox(height: 12),
                  Text(error, style: TextStyle(color: context.palette.amber)),
                ],
                if (_result case final result?) ...[
                  const Divider(height: 30),
                  Row(
                    children: [
                      Expanded(
                        child: SelectableText(
                          result,
                          style: Theme.of(context).textTheme.headlineMedium,
                        ),
                      ),
                      HintIconButton(
                        tooltip: 'Copy result',
                        onPressed: () =>
                            Clipboard.setData(ClipboardData(text: result)),
                        icon: const Icon(Icons.copy_outlined),
                      ),
                    ],
                  ),
                  if (result.length <= calculatorInputLimit)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () => _useResult(result),
                        child: const Text('Use result as first number'),
                      ),
                    ),
                ],
              ],
            ),
          ),
          if (_history.isNotEmpty) ...[
            const SizedBox(height: 14),
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'History',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  for (final entry in _history)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: SelectableText(
                        '${entry.expression} = ${entry.result}',
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    ),
  );
}
