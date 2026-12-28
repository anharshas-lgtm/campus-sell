import 'package:flutter/material.dart';
import '../services/department_service.dart';

/// Shared dynamic Department picker/input backed by [DepartmentService].
/// Shows existing departments for [campusId] so students pick instead of
/// creating redundant spelling variants, while still letting users add new ones.
class DepartmentAutocompleteField extends StatefulWidget {
  final String campusId;
  final TextEditingController controller;
  final InputDecoration decoration;
  final ValueChanged<String>? onChanged;

  const DepartmentAutocompleteField({
    super.key,
    required this.campusId,
    required this.controller,
    required this.decoration,
    this.onChanged,
  });

  @override
  State<DepartmentAutocompleteField> createState() =>
      _DepartmentAutocompleteFieldState();
}

class _DepartmentAutocompleteFieldState
    extends State<DepartmentAutocompleteField> {
  final _service = DepartmentService();
  List<String> _departments = [];
  bool _loading = true;
  bool _showSuggestions = false;

  @override
  void initState() {
    super.initState();
    _load();
    widget.controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(covariant DepartmentAutocompleteField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.campusId != widget.campusId) {
      _load();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    super.dispose();
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
    widget.onChanged?.call(widget.controller.text);
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final list = await _service.fetchDepartments(widget.campusId);
    if (mounted) {
      setState(() {
        _departments = list;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = widget.controller.text.trim().toLowerCase();
    final filtered = query.isEmpty
        ? _departments
        : _departments
            .where((d) => d.toLowerCase().contains(query))
            .toList();
    final exactExists = query.isNotEmpty &&
        _departments.any((d) => d.toLowerCase() == query);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: widget.controller,
          onTap: () => setState(() => _showSuggestions = true),
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w400,
            color: Colors.black87,
          ),
          decoration: widget.decoration.copyWith(
            suffixIcon: IconButton(
              icon: Icon(
                _showSuggestions
                    ? Icons.keyboard_arrow_up
                    : Icons.keyboard_arrow_down,
                color: Colors.deepPurple,
              ),
              onPressed: () =>
                  setState(() => _showSuggestions = !_showSuggestions),
            ),
          ),
        ),
        if (_showSuggestions || query.isNotEmpty) ...[
          const SizedBox(height: 6),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: LinearProgressIndicator(minHeight: 2),
            )
          else if (filtered.isNotEmpty || (!exactExists && query.isNotEmpty))
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 165),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: const Color(0xFFF8F6FF),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: Colors.deepPurple.withOpacity(0.18),
                ),
              ),
              child: SingleChildScrollView(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    ...filtered.map((dept) {
                      final isSelected =
                          dept.toLowerCase() == query;
                      return GestureDetector(
                        onTap: () {
                          widget.controller.text = dept;
                          widget.controller.selection =
                              TextSelection.fromPosition(
                            TextPosition(offset: dept.length),
                          );
                          setState(() => _showSuggestions = false);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? Colors.deepPurple
                                : Colors.white,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: isSelected
                                  ? Colors.deepPurple
                                  : Colors.deepPurple.withOpacity(0.25),
                            ),
                          ),
                          child: Text(
                            dept,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: isSelected
                                  ? Colors.white
                                  : Colors.deepPurple,
                            ),
                          ),
                        ),
                      );
                    }),
                    if (!exactExists && widget.controller.text.trim().isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.green.shade50,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: Colors.green.shade300),
                        ),
                        child: Text(
                          '+ Will add "${DepartmentService.normalizeLabel(widget.controller.text)}"',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: Colors.green.shade800,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ],
    );
  }
}
