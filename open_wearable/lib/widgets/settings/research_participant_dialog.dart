import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_l10n.dart';
import '../../models/research_participant.dart';
import '../../models/research_participant_registry.dart';
import '../../view_models/sensor_recorder_provider_facade.dart';

Future<void> showResearchParticipantDialog(
  BuildContext context,
  SensorRecorderProvider recorder,
) {
  return showDialog<void>(
    context: context,
    builder: (_) => _ResearchParticipantDialog(recorder: recorder),
  );
}

class _ResearchParticipantDialog extends StatefulWidget {
  const _ResearchParticipantDialog({required this.recorder});

  final SensorRecorderProvider recorder;

  @override
  State<_ResearchParticipantDialog> createState() =>
      _ResearchParticipantDialogState();
}

class _ResearchParticipantDialogState
    extends State<_ResearchParticipantDialog> {
  SensorRecorderProvider get recorder => widget.recorder;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !recorder.isRecordingLocked) {
        recorder.loadResearchParticipants();
      }
    });
  }

  Future<void> _change(Future<void> Function() action) async {
    setState(() => _error = null);
    try {
      await action();
    } on StateError catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not save. Try again.');
    }
  }

  Future<void> _editProfile([ResearchParticipantProfile? profile]) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _ParticipantForm(
        recorder: recorder,
        profile: profile,
      ),
    );
  }

  Future<void> _newVisit(ResearchParticipantProfile profile) async {
    final started = await showDialog<bool>(
      context: context,
      builder: (_) => _ParticipantForm(
        recorder: recorder,
        profile: profile,
        newVisit: true,
      ),
    );
    if (mounted && started == true) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: recorder,
      builder: (context, _) {
        final registry = recorder.participants;
        final profile = registry.selectedProfile;
        final latestVisit = registry.latestVisit;
        final activeVisit = registry.activeVisit;
        final preview = recorder.researchParticipant;
        final pending = recorder.isParticipantChangePending;
        final loadError = recorder.participantLoadError;
        final locked = recorder.isRecordingLocked;
        final enabled = !locked && !pending && loadError == null;
        final error = _error ?? loadError;
        final selectedId = profile != null &&
                registry.profiles.any((item) => item.id == profile.id)
            ? profile.id
            : null;
        return AlertDialog(
          scrollable: true,
          title: Text(context.tr('Participant')),
          content: SizedBox(
            width: 400,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (registry.profiles.isNotEmpty)
                  DropdownButtonFormField<String>(
                    key: ValueKey(
                      'participant:${selectedId ?? 'none'}|${registry.profiles.map((item) => item.id).join(',')}',
                    ),
                    initialValue: selectedId,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: context.tr('Select participant'),
                      border: const OutlineInputBorder(),
                    ),
                    items: [
                      for (final item in registry.profiles)
                        DropdownMenuItem<String>(
                          value: item.id,
                          child: Text(
                            '${item.id} · ${item.name}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: enabled
                        ? (id) {
                            if (id != null && id != profile?.id) {
                              _change(
                                () => recorder.selectParticipantProfile(id),
                              );
                            }
                          }
                        : null,
                  )
                else if (!pending && loadError == null)
                  Text(context.tr('Create a profile to start a visit.')),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton.icon(
                      onPressed: enabled ? _editProfile : null,
                      icon: const Icon(Icons.person_add_alt_1_outlined),
                      label: Text(context.tr('New Participant')),
                    ),
                    if (profile != null)
                      TextButton(
                        onPressed: enabled ? () => _editProfile(profile) : null,
                        child: Text(context.tr('Edit Profile')),
                      ),
                  ],
                ),
                if (profile != null) ...[
                  const Divider(),
                  if (preview != null)
                    Text(
                      context.trFormat(
                        'Estimated HRmax · {maximum} bpm',
                        {'maximum': preview.estimatedHrmaxBpm},
                      ),
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  const SizedBox(height: 8),
                  if (latestVisit != null)
                    Text(
                      '${context.tr(activeVisit != null ? 'Active visit' : 'Last visit')} · '
                      '${latestVisit.id} · '
                      '${MaterialLocalizations.of(context).formatCompactDate(latestVisit.startedAt.toLocal())}',
                    ),
                  if (activeVisit != null)
                    Text(
                      context.trFormat(
                        'Next recording · {id}',
                        {'id': activeVisit.nextRecordingId},
                      ),
                    ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      FilledButton(
                        onPressed: enabled ? () => _newVisit(profile) : null,
                        child: Text(context.tr('New Visit')),
                      ),
                      if (activeVisit == null && latestVisit != null)
                        OutlinedButton(
                          onPressed: enabled
                              ? () => _change(recorder.resumeParticipantVisit)
                              : null,
                          child: Text(context.tr('Resume Last Visit')),
                        ),
                    ],
                  ),
                ],
                if (pending) const LinearProgressIndicator(),
                if (locked)
                  Text(context.tr('Participant is locked during recording.')),
                if (error != null)
                  Text(
                    context.tr(error),
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                if (loadError != null)
                  TextButton(
                    onPressed:
                        pending ? null : recorder.loadResearchParticipants,
                    child: Text(context.tr('Retry')),
                  ),
              ],
            ),
          ),
          actions: [
            if (profile != null)
              TextButton(
                onPressed: enabled
                    ? () =>
                        _change(() => recorder.selectParticipantProfile(null))
                    : null,
                child: Text(context.tr('Clear Selection')),
              ),
            TextButton(
              onPressed: pending ? null : () => Navigator.of(context).pop(),
              child: Text(context.tr('Done')),
            ),
          ],
        );
      },
    );
  }
}

class _ParticipantForm extends StatefulWidget {
  const _ParticipantForm({
    required this.recorder,
    required this.profile,
    this.newVisit = false,
  });

  final SensorRecorderProvider recorder;
  final ResearchParticipantProfile? profile;
  final bool newVisit;

  @override
  State<_ParticipantForm> createState() => _ParticipantFormState();
}

class _ParticipantFormState extends State<_ParticipantForm> {
  final _form = GlobalKey<FormState>();
  late final String _id =
      widget.profile?.id ?? widget.recorder.participants.nextParticipantId;
  late String _name = widget.profile?.name ?? '';
  late String _year = widget.profile?.birthYear.toString() ?? '';
  late String _month = widget.profile?.birthMonth.toString() ?? '';
  late ParticipantSex? _sex = widget.profile?.sex;
  late String _height = _measurementText(widget.profile?.heightCm);
  late String _weight = _measurementText(widget.profile?.weightKg);
  String? _error;
  bool _saving = false;

  static String _measurementText(double? value) {
    if (value == null) return '';
    return value.toString().replaceFirst(RegExp(r'\.0$'), '');
  }

  static double? _measurement(String? value) =>
      double.tryParse((value ?? '').trim().replaceAll(',', '.'));

  static String? _validateMeasurement(BuildContext context, String? value) {
    final number = _measurement(value);
    return number != null && number.isFinite && number > 0
        ? null
        : context.tr('Enter a positive number');
  }

  int? _birthAge(DateTime date) {
    final year = int.tryParse(_year);
    final month = int.tryParse(_month);
    if (year == null ||
        _year.length != 4 ||
        month == null ||
        month < 1 ||
        month > 12) {
      return null;
    }
    final age = ResearchParticipantProfile.ageAtMonth(year, month, date);
    return ResearchParticipant.isValidAge(age) ? age : null;
  }

  Future<void> _save() async {
    if (_saving || _form.currentState?.validate() != true) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final height = _measurement(_height)!;
      final weight = _measurement(_weight)!;
      if (widget.newVisit) {
        await widget.recorder.startParticipantVisit(height, weight);
      } else {
        await widget.recorder.saveParticipantProfile(
          ResearchParticipantProfile(
            id: _id,
            name: _name.trim(),
            birthYear: int.parse(_year),
            birthMonth: int.parse(_month),
            sex: _sex!,
            heightCm: height,
            weightKg: weight,
          ),
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } on StateError catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not save. Try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final visit = widget.newVisit;
    final recorder = widget.recorder;
    final age = _birthAge(DateTime.now());
    return ListenableBuilder(
      listenable: recorder,
      builder: (context, _) {
        final enabled = !recorder.isRecordingLocked &&
            !recorder.isParticipantChangePending &&
            !_saving;
        return AlertDialog(
          scrollable: true,
          title: Text(
            context.tr(
              visit
                  ? 'New Visit'
                  : widget.profile == null
                      ? 'New Participant'
                      : 'Edit Profile',
            ),
          ),
          content: SizedBox(
            width: 400,
            child: Form(
              key: _form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    visit
                        ? '$_id · $_name'
                        : context.trFormat(
                            'Participant ID · {id}',
                            {'id': _id},
                          ),
                  ),
                  const SizedBox(height: 12),
                  if (!visit) ...[
                    TextFormField(
                      enabled: enabled,
                      initialValue: _name,
                      textCapitalization: TextCapitalization.words,
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                        labelText: context.tr('Full name'),
                      ),
                      validator: (value) => (value ?? '').trim().isEmpty
                          ? context.tr('Enter the participant name')
                          : null,
                      onChanged: (value) => _name = value,
                    ),
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: TextFormField(
                            enabled: enabled,
                            initialValue: _year,
                            keyboardType: TextInputType.number,
                            textInputAction: TextInputAction.next,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                              LengthLimitingTextInputFormatter(4),
                            ],
                            decoration: InputDecoration(
                              labelText: context.tr('Birth year'),
                              hintText: context.tr('YYYY'),
                            ),
                            validator: (_) {
                              final year = int.tryParse(_year);
                              final now = DateTime.now();
                              if (_year.length != 4 ||
                                  year == null ||
                                  year > now.year ||
                                  now.year - year > 220) {
                                return context.tr('Check year');
                              }
                              return null;
                            },
                            onChanged: (value) => setState(() => _year = value),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextFormField(
                            enabled: enabled,
                            initialValue: _month,
                            keyboardType: TextInputType.number,
                            textInputAction: TextInputAction.next,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                              LengthLimitingTextInputFormatter(2),
                            ],
                            decoration: InputDecoration(
                              labelText: context.tr('Birth month'),
                              hintText: context.tr('MM'),
                            ),
                            validator: (_) => _birthAge(DateTime.now()) == null
                                ? context.tr('Check date')
                                : null,
                            onChanged: (value) =>
                                setState(() => _month = value),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<ParticipantSex>(
                      key: ValueKey(_sex),
                      initialValue: _sex,
                      isExpanded: true,
                      decoration: InputDecoration(labelText: context.tr('Sex')),
                      items: [
                        for (final sex in ParticipantSex.values)
                          DropdownMenuItem(
                            value: sex,
                            child: Text(context.tr(sex.label)),
                          ),
                      ],
                      onChanged: enabled
                          ? (value) => setState(() => _sex = value)
                          : null,
                      validator: (value) =>
                          value == null ? context.tr('Select a value') : null,
                    ),
                    const SizedBox(height: 12),
                  ] else ...[
                    Text(context.tr('Confirm the measurements for this visit.')),
                    const SizedBox(height: 12),
                  ],
                  TextFormField(
                    enabled: enabled,
                    initialValue: _height,
                    textInputAction: TextInputAction.next,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: context.tr('Height (cm)'),
                    ),
                    validator: (value) => _validateMeasurement(context, value),
                    onChanged: (value) => _height = value,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    enabled: enabled,
                    initialValue: _weight,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: context.tr('Weight (kg)'),
                    ),
                    validator: (value) => _validateMeasurement(context, value),
                    onChanged: (value) => _weight = value,
                  ),
                  if (age != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      context.trFormat(
                        'Estimated HRmax · {maximum} bpm',
                        {'maximum': ResearchParticipant.estimateHrmax(age)},
                      ),
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ],
                  if (_saving) ...[
                    const SizedBox(height: 12),
                    const LinearProgressIndicator(),
                  ],
                  if (_error != null)
                    Text(
                      context.tr(_error!),
                      style:
                          TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: _saving ? null : () => Navigator.of(context).pop(),
              child: Text(context.tr('Cancel')),
            ),
            FilledButton(
              onPressed: enabled ? _save : null,
              child: Text(context.tr(visit ? 'Start Visit' : 'Save')),
            ),
          ],
        );
      },
    );
  }
}
