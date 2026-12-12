import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/widgets/anv_form.dart';
import 'package:anvatrix_crm/widgets/app_text_field.dart';

/// Matches the labelled field regardless of which generation it belongs to.
///
/// Screens migrate from `AppTextField` to the adopted `AnvField` one at a time
/// (`D-035`), so for the length of that migration BOTH exist in the product and
/// a finder that knows only one silently stops finding anything. Both render
/// their label above the input, so matching text inside the `TextFormField`
/// does not identify the control either.
bool _isLabelledField(Widget w, String label) =>
    (w is AppTextField && w.label == label) ||
    (w is AnvField && w.label == label);

/// Finds the editable control owned by the field with [label].
Finder findAppTextField(String label) => find.descendant(
  of: find.byWidgetPredicate(
    (widget) => _isLabelledField(widget, label),
    description: 'a labelled field "$label"',
  ),
  matching: find.byType(TextFormField),
);

/// Finds the Material input decorator belonging to the labeled app field.
Finder findAppTextFieldDecorator(String label) => find.descendant(
  of: find.byWidgetPredicate(
    (widget) => _isLabelledField(widget, label),
    description: 'a labelled field "$label"',
  ),
  matching: find.byType(InputDecorator),
);
