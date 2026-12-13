class ProductTaxPreview {
  const ProductTaxPreview({
    required this.taxEnabled,
    required this.taxable,
    required this.exempt,
    required this.priceIncludesTax,
    required this.inputPrice,
    required this.baseAmount,
    required this.taxAmount,
    required this.exemptAmount,
    required this.finalAmount,
    required this.rate,
  });

  final bool taxEnabled;
  final bool taxable;
  final bool exempt;
  final bool priceIncludesTax;
  final double inputPrice;
  final double baseAmount;
  final double taxAmount;
  final double exemptAmount;
  final double finalAmount;
  final double rate;

  String get mode => !taxEnabled || exempt
      ? 'NO_TAX'
      : priceIncludesTax
      ? 'TAX_INCLUDED'
      : 'TAX_ADDED';
}

class ProductCartTaxLineInput {
  const ProductCartTaxLineInput({
    required this.price,
    required this.quantity,
    this.lineDiscountAmount = 0,
    this.taxTreatment = 'INHERIT',
    this.taxRate,
    this.taxPriceMode,
  });

  final double price;
  final double quantity;
  final double lineDiscountAmount;
  final String taxTreatment;
  final double? taxRate;
  final String? taxPriceMode;
}

class ProductCartTaxLineResult {
  const ProductCartTaxLineResult({
    required this.preview,
    required this.grossAmount,
    required this.lineDiscountAmount,
    required this.generalDiscountAmount,
    required this.discountAmount,
  });

  final ProductTaxPreview preview;
  final double grossAmount;
  final double lineDiscountAmount;
  final double generalDiscountAmount;
  final double discountAmount;
}

class ProductCartTaxSummary {
  const ProductCartTaxSummary({
    required this.lines,
    required this.subtotal,
    required this.discountAmount,
    required this.generalDiscountAmount,
    required this.taxableBase,
    required this.taxAmount,
    required this.exemptAmount,
    required this.total,
    required this.taxEnabled,
  });

  final List<ProductCartTaxLineResult> lines;
  final double subtotal;
  final double discountAmount;
  final double generalDiscountAmount;
  final double taxableBase;
  final double taxAmount;
  final double exemptAmount;
  final double total;
  final bool taxEnabled;
}

class ProductTaxPreviewCalculator {
  const ProductTaxPreviewCalculator._();

  static double roundUnitPrice(double value) => _roundMoney(value);
  static double lineAmount(double unitPrice, double quantity) => _multiplyMoney(unitPrice, quantity);

  static double discountedUnitPrice({required double originalPrice, required double discountValue, bool percentage = false}) {
    final base = _decimalFraction(originalPrice);
    final discount = _decimalFraction(discountValue);
    final numerator = percentage
        ? base.numerator * (BigInt.from(100) * discount.denominator - discount.numerator)
        : base.numerator * discount.denominator - discount.numerator * base.denominator;
    final denominator = percentage
        ? base.denominator * discount.denominator * BigInt.from(100)
        : base.denominator * discount.denominator;
    return numerator <= BigInt.zero ? 0 : _fractionMoney(numerator, denominator);
  }

  static ProductCartTaxSummary calculateCart({
    required List<ProductCartTaxLineInput> lines,
    required bool companyTaxEnabled,
    required bool companyPricesIncludeTax,
    required double companyDefaultTaxRate,
    double globalDiscountAmount = 0,
  }) {
    final grossAmounts = <double>[];
    final lineDiscounts = <double>[];
    final eligibleNetAmounts = <double>[];
    for (final line in lines) {
      final gross = _multiplyMoney(
        line.price < 0 ? 0.0 : line.price,
        line.quantity <= 0 ? 1 : line.quantity,
      );
      final lineDiscount = _roundMoney(
        line.lineDiscountAmount < 0
            ? 0
            : line.lineDiscountAmount > gross
            ? gross
            : line.lineDiscountAmount,
      );
      grossAmounts.add(gross);
      lineDiscounts.add(lineDiscount);
      eligibleNetAmounts.add(_roundMoney(gross - lineDiscount));
    }

    final subtotal = _roundMoney(
      grossAmounts.fold<double>(0, (sum, value) => sum + value),
    );
    final eligibleSubtotal = _roundMoney(
      eligibleNetAmounts.fold<double>(0, (sum, value) => sum + value),
    );
    final generalDiscount = _roundMoney(
      globalDiscountAmount <= 0
          ? 0
          : globalDiscountAmount > eligibleSubtotal
          ? eligibleSubtotal
          : globalDiscountAmount,
    );
    final generalDiscounts = _allocateProportionalDiscount(
      amounts: eligibleNetAmounts,
      discount: generalDiscount,
    );

    final results = <ProductCartTaxLineResult>[];
    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      final discount = _roundMoney(
        lineDiscounts[index] + generalDiscounts[index],
      );
      final preview = calculate(
        price: grossAmounts[index],
        quantity: 1,
        discountAmount: discount,
        companyTaxEnabled: companyTaxEnabled,
        companyPricesIncludeTax: companyPricesIncludeTax,
        companyDefaultTaxRate: companyDefaultTaxRate,
        taxTreatment: line.taxTreatment,
        taxRate: line.taxRate,
        taxPriceMode: line.taxPriceMode,
      );
      results.add(
        ProductCartTaxLineResult(
          preview: preview,
          grossAmount: grossAmounts[index],
          lineDiscountAmount: lineDiscounts[index],
          generalDiscountAmount: generalDiscounts[index],
          discountAmount: discount,
        ),
      );
    }

    _alignTaxByRate(results);
    return ProductCartTaxSummary(
      lines: results,
      subtotal: subtotal,
      discountAmount: _roundMoney(
        results.fold<double>(0, (sum, line) => sum + line.discountAmount),
      ),
      generalDiscountAmount: _roundMoney(
        results.fold<double>(
          0,
          (sum, line) => sum + line.generalDiscountAmount,
        ),
      ),
      taxableBase: _roundMoney(
        results.fold<double>(0, (sum, line) => sum + line.preview.baseAmount),
      ),
      taxAmount: _roundMoney(
        results.fold<double>(0, (sum, line) => sum + line.preview.taxAmount),
      ),
      exemptAmount: _roundMoney(
        results.fold<double>(0, (sum, line) => sum + line.preview.exemptAmount),
      ),
      total: _roundMoney(
        results.fold<double>(0, (sum, line) => sum + line.preview.finalAmount),
      ),
      taxEnabled: companyTaxEnabled,
    );
  }

  // Keep cent allocation in the same rate/mode groups as the authoritative API.
  // Integer fractions avoid binary-float ties changing which line gets a cent.
  static void _alignTaxByRate(List<ProductCartTaxLineResult> results) {
    final groups = <String, List<int>>{};
    for (var index = 0; index < results.length; index++) {
      final preview = results[index].preview;
      if (!preview.taxable) continue;
      final key =
          '${preview.priceIncludesTax}:${preview.rate.toStringAsFixed(6)}';
      (groups[key] ??= []).add(index);
    }
    for (final indices in groups.values) {
      final included = results[indices.first].preview.priceIncludesTax;
      final exact = <int, ({BigInt numerator, BigInt denominator})>{};
      var targetNumerator = BigInt.zero;
      var targetDenominator = BigInt.one;
      var current = 0;
      for (final index in indices) {
        final preview = results[index].preview;
        final rate = _decimalFraction(preview.rate);
        final cents = BigInt.from((preview.inputPrice * 100).round());
        final numerator = included
            ? cents * rate.denominator
            : cents * rate.numerator;
        final denominator = included
            ? rate.denominator + rate.numerator
            : rate.denominator;
        exact[index] = (numerator: numerator, denominator: denominator);
        targetNumerator =
            targetNumerator * denominator + numerator * targetDenominator;
        targetDenominator *= denominator;
        final divisor = targetNumerator.gcd(targetDenominator);
        targetNumerator ~/= divisor;
        targetDenominator ~/= divisor;
        current += ((included ? preview.baseAmount : preview.taxAmount) * 100)
            .round();
      }
      // Included-tax target uses aggregate final amount / (1 + first rate).
      if (included) {
        final rate = _decimalFraction(results[indices.first].preview.rate);
        targetNumerator =
            BigInt.from(
              indices.fold<int>(
                0,
                (sum, index) =>
                    sum + (results[index].preview.finalAmount * 100).round(),
              ),
            ) *
            rate.denominator;
        targetDenominator = rate.denominator + rate.numerator;
      }
      final target =
          ((targetNumerator * BigInt.two + targetDenominator) ~/
                  (targetDenominator * BigInt.two))
              .toInt();
      final difference = target - current;
      if (difference == 0) continue;
      final step = difference > 0 ? 1 : -1;
      final ordered = List<int>.of(indices)
        ..sort((a, b) {
          final left = exact[a]!;
          final right = exact[b]!;
          final aPreview = results[a].preview;
          final bPreview = results[b].preview;
          final aRounded =
              ((included ? aPreview.baseAmount : aPreview.taxAmount) * 100)
                  .round();
          final bRounded =
              ((included ? bPreview.baseAmount : bPreview.taxAmount) * 100)
                  .round();
          final comparison =
              ((left.numerator - BigInt.from(aRounded) * left.denominator) *
                      right.denominator)
                  .compareTo(
                    (right.numerator -
                            BigInt.from(bRounded) * right.denominator) *
                        left.denominator,
                  );
          return comparison == 0
              ? a.compareTo(b)
              : (step > 0 ? -comparison : comparison);
        });
      var remaining = difference.abs();
      var cursor = 0;
      while (remaining > 0) {
        final index = ordered[cursor++ % ordered.length];
        final line = results[index];
        final preview = line.preview;
        final baseCents =
            (preview.baseAmount * 100).round() + (included ? step : 0);
        final taxCents = included
            ? (preview.finalAmount * 100).round() - baseCents
            : (preview.taxAmount * 100).round() + step;
        if (!included && taxCents < 0) continue;
        results[index] = ProductCartTaxLineResult(
          preview: ProductTaxPreview(
            taxEnabled: preview.taxEnabled,
            taxable: preview.taxable,
            exempt: preview.exempt,
            priceIncludesTax: included,
            inputPrice: preview.inputPrice,
            baseAmount: baseCents / 100,
            taxAmount: taxCents / 100,
            exemptAmount: preview.exemptAmount,
            finalAmount: included
                ? preview.finalAmount
                : (baseCents + taxCents) / 100,
            rate: preview.rate,
          ),
          grossAmount: line.grossAmount,
          lineDiscountAmount: line.lineDiscountAmount,
          generalDiscountAmount: line.generalDiscountAmount,
          discountAmount: line.discountAmount,
        );
        remaining--;
      }
    }
  }

  static ({BigInt numerator, BigInt denominator}) _decimalFraction(
    double value,
  ) {
    final parts = value.toString().toLowerCase().split('e');
    final digits = parts.first.split('.');
    final decimals = digits.length > 1 ? digits[1].length : 0;
    final power = (parts.length > 1 ? int.parse(parts[1]) : 0) - decimals;
    final coefficient = BigInt.parse(digits.join());
    return power >= 0
        ? (
            numerator: coefficient * BigInt.from(10).pow(power),
            denominator: BigInt.one,
          )
        : (numerator: coefficient, denominator: BigInt.from(10).pow(-power));
  }

  static double generalDiscountAmountFromPercent({
    required List<ProductCartTaxLineInput> lines,
    required double percent,
  }) {
    if (percent <= 0 || lines.isEmpty) return 0;
    final boundedPercent = percent > 100 ? 100.0 : percent;
    final base = lines.fold<double>(0, (sum, line) {
      final qty = line.quantity <= 0 ? 1.0 : line.quantity;
      final gross = _multiplyMoney(line.price < 0 ? 0.0 : line.price, qty);
      final lineDiscount = _roundMoney(
        line.lineDiscountAmount < 0
            ? 0
            : line.lineDiscountAmount > gross
            ? gross
            : line.lineDiscountAmount,
      );
      return sum + _roundMoney(gross - lineDiscount);
    });
    final amount = _decimalFraction(base);
    final percentage = _decimalFraction(boundedPercent);
    return _fractionMoney(
      amount.numerator * percentage.numerator,
      amount.denominator * percentage.denominator * BigInt.from(100),
    );
  }

  static ProductTaxPreview calculate({
    required double price,
    required bool companyTaxEnabled,
    required bool companyPricesIncludeTax,
    required double companyDefaultTaxRate,
    double quantity = 1,
    double discountAmount = 0,
    String taxTreatment = 'INHERIT',
    double? taxRate,
    String? taxPriceMode,
  }) {
    final qty = quantity <= 0 ? 1.0 : quantity;
    final gross = _multiplyMoney(price < 0 ? 0.0 : price, qty);
    final discount = _roundMoney(
      (discountAmount < 0
              ? 0.0
              : discountAmount > gross
              ? gross
              : discountAmount)
          .toDouble(),
    );
    final input = _roundMoney(gross - discount);
    if (!companyTaxEnabled) {
      return _noTax(input, taxEnabled: false);
    }

    final treatment = taxTreatment.trim().toUpperCase();
    if (treatment == 'EXEMPT') {
      return _noTax(input, taxEnabled: true);
    }

    final effectiveRate = taxRate ?? companyDefaultTaxRate;
    if (effectiveRate <= 0) {
      return _noTax(input, taxEnabled: true);
    }

    final priceMode = (taxPriceMode ?? '').trim().toUpperCase();
    if (priceMode == 'NO_TAX') {
      return _noTax(input, taxEnabled: true);
    }
    final includesTax = priceMode == 'TAX_INCLUDED'
        ? true
        : priceMode == 'TAX_ADDED'
        ? false
        : companyPricesIncludeTax;

    if (includesTax) {
      final inputFraction = _decimalFraction(input);
      final rateFraction = _decimalFraction(effectiveRate);
      final base = _fractionMoney(
        inputFraction.numerator * rateFraction.denominator,
        inputFraction.denominator *
            (rateFraction.denominator + rateFraction.numerator),
      );
      final tax = _roundMoney(input - base);
      return ProductTaxPreview(
        taxEnabled: true,
        taxable: true,
        exempt: false,
        priceIncludesTax: true,
        inputPrice: input,
        baseAmount: base,
        taxAmount: tax,
        exemptAmount: 0,
        finalAmount: input,
        rate: effectiveRate,
      );
    }

    final tax = _multiplyMoney(input, effectiveRate);
    return ProductTaxPreview(
      taxEnabled: true,
      taxable: true,
      exempt: false,
      priceIncludesTax: false,
      inputPrice: input,
      baseAmount: input,
      taxAmount: tax,
      exemptAmount: 0,
      finalAmount: _roundMoney(input + tax),
      rate: effectiveRate,
    );
  }

  static ProductTaxPreview _noTax(double price, {required bool taxEnabled}) {
    return ProductTaxPreview(
      taxEnabled: taxEnabled,
      taxable: false,
      exempt: true,
      priceIncludesTax: false,
      inputPrice: price,
      baseAmount: 0,
      taxAmount: 0,
      exemptAmount: price,
      finalAmount: price,
      rate: 0,
    );
  }

  static double _roundMoney(double value) {
    final fraction = _decimalFraction(value);
    return _fractionMoney(fraction.numerator, fraction.denominator);
  }

  static double _multiplyMoney(double left, double right) {
    final a = _decimalFraction(left);
    final b = _decimalFraction(right);
    return _fractionMoney(
      a.numerator * b.numerator,
      a.denominator * b.denominator,
    );
  }

  static double _fractionMoney(BigInt numerator, BigInt denominator) {
    final scaled = numerator.abs() * BigInt.from(100);
    final cents =
        (scaled * BigInt.two + denominator) ~/ (denominator * BigInt.two);
    return (numerator.isNegative ? -cents : cents).toDouble() / 100;
  }

  static List<double> _allocateProportionalDiscount({
    required List<double> amounts,
    required double discount,
  }) {
    final amountCents = amounts
        .map((value) => (_roundMoney(value) * 100).round())
        .toList(growable: false);
    final totalCents = amountCents.fold<int>(0, (sum, value) => sum + value);
    final discountCents = (_roundMoney(discount) * 100).round().clamp(
      0,
      totalCents,
    );
    if (amountCents.isEmpty || totalCents <= 0 || discountCents <= 0) {
      return List<double>.filled(amounts.length, 0);
    }

    final allocations = List<int>.filled(amountCents.length, 0);
    final remainders = <({int index, BigInt remainder})>[];
    var assigned = 0;
    for (var index = 0; index < amountCents.length; index++) {
      final numerator = BigInt.from(amountCents[index]) * BigInt.from(discountCents);
      final denominator = BigInt.from(totalCents);
      final base = (numerator ~/ denominator).toInt();
      allocations[index] = base.clamp(0, amountCents[index]);
      assigned += allocations[index];
      remainders.add((index: index, remainder: numerator % denominator));
    }

    remainders.sort(
      (a, b) => b.remainder.compareTo(a.remainder) != 0
          ? b.remainder.compareTo(a.remainder)
          : a.index.compareTo(b.index),
    );
    var remaining = discountCents - assigned;
    while (remaining > 0) {
      var changed = false;
      for (final entry in remainders) {
        if (remaining <= 0) break;
        if (allocations[entry.index] >= amountCents[entry.index]) continue;
        allocations[entry.index] += 1;
        remaining -= 1;
        changed = true;
      }
      if (!changed) break;
    }

    return allocations.map((cents) => cents / 100).toList(growable: false);
  }
}
