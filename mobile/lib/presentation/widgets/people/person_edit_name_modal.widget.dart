import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/widgets/common/save_and_close.dart';

class PersonNameEditForm extends ConsumerStatefulWidget {
  final Person person;

  const PersonNameEditForm({super.key, required this.person});

  @override
  ConsumerState<PersonNameEditForm> createState() => _PersonNameEditFormState();
}

class _PersonNameEditFormState extends ConsumerState<PersonNameEditForm> {
  late final TextEditingController _formController;

  @override
  void initState() {
    super.initState();
    _formController = TextEditingController(text: widget.person.name);
  }

  Future<String?> _save() async {
    final name = _formController.text;
    if (await ref.read(Store.people).updateName(widget.person.id, name) == 0) {
      throw StateError('this person is gone');
    }
    return name;
  }

  @override
  void dispose() {
    _formController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(context.t.edit_name, style: const TextStyle(fontWeight: FontWeight.bold)),
      content: SingleChildScrollView(
        child: TextFormField(
          controller: _formController,
          textCapitalization: TextCapitalization.words,
          autofocus: true,
          decoration: InputDecoration(hintText: context.t.name, border: const OutlineInputBorder()),
        ),
      ),
      actions: [SaveAndCloseButtons(onSave: _save)],
    );
  }
}
