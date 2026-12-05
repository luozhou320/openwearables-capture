import 'research_participant.dart';

enum ParticipantSex {
  female('Female'),
  male('Male'),
  intersex('Intersex'),
  undisclosed('Prefer not to say');

  const ParticipantSex(this.label);
  final String label;
}

class ResearchParticipantProfile {
  const ResearchParticipantProfile({
    required this.id,
    required this.name,
    required this.birthYear,
    required this.birthMonth,
    required this.sex,
    required this.heightCm,
    required this.weightKg,
  });

  final String id;
  final String name;
  final int birthYear;
  final int birthMonth;
  final ParticipantSex sex;
  final double heightCm;
  final double weightKg;

  int ageAt(DateTime date) => ageAtMonth(birthYear, birthMonth, date);

  static int ageAtMonth(int birthYear, int birthMonth, DateTime date) =>
      date.year - birthYear - (date.month < birthMonth ? 1 : 0);

  ResearchParticipantProfile withMeasurements(
    double heightCm,
    double weightKg,
  ) {
    return ResearchParticipantProfile(
      id: id,
      name: name,
      birthYear: birthYear,
      birthMonth: birthMonth,
      sex: sex,
      heightCm: heightCm,
      weightKg: weightKg,
    );
  }

  factory ResearchParticipantProfile.fromJson(Map<String, dynamic> json) {
    return ResearchParticipantProfile(
      id: json['id'] as String,
      name: json['name'] as String,
      birthYear: json['birth_year'] as int,
      birthMonth: json['birth_month'] as int,
      sex: ParticipantSex.values.byName(json['sex'] as String),
      heightCm: (json['height_cm'] as num).toDouble(),
      weightKg: (json['weight_kg'] as num).toDouble(),
    );
  }

  Map<String, Object> toJson() => {
        'id': id,
        'name': name,
        'birth_year': birthYear,
        'birth_month': birthMonth,
        'sex': sex.name,
        'height_cm': heightCm,
        'weight_kg': weightKg,
      };
}

class ResearchVisit {
  const ResearchVisit({
    required this.participant,
    required this.number,
    required this.startedAt,
    required this.sex,
    required this.heightCm,
    required this.weightKg,
    this.recordings = 0,
  });

  final ResearchParticipant participant;
  final int number;
  final DateTime startedAt;
  final ParticipantSex sex;
  final double heightCm;
  final double weightKg;
  final int recordings;

  String get id => '${participant.id}-V${_twoDigits(number)}';
  String get nextRecordingId => '$id-R${_twoDigits(recordings + 1)}';

  ResearchVisit reserveRecording() => ResearchVisit(
        participant: participant,
        number: number,
        startedAt: startedAt,
        sex: sex,
        heightCm: heightCm,
        weightKg: weightKg,
        recordings: recordings + 1,
      );

  Map<String, Object> get participantMetadata => {
        ...participant.toJson(),
        'sex': sex.name,
        'height_cm': heightCm,
        'weight_kg': weightKg,
      };

  Map<String, Object> get visitMetadata => {
        'id': id,
        'number': number,
        'started_at_utc': startedAt.toUtc().toIso8601String(),
      };

  Map<String, Object> get nextRecordingMetadata => {
        'id': nextRecordingId,
        'number': recordings + 1,
      };

  factory ResearchVisit.fromJson(Map<String, dynamic> json) {
    return ResearchVisit(
      participant: ResearchParticipant(
        id: json['participant_id'] as String,
        ageYears: json['age_years'] as int,
      ),
      number: json['number'] as int,
      startedAt: DateTime.parse(json['started_at_utc'] as String),
      sex: ParticipantSex.values.byName(json['sex'] as String),
      heightCm: (json['height_cm'] as num).toDouble(),
      weightKg: (json['weight_kg'] as num).toDouble(),
      recordings: json['recordings'] as int,
    );
  }

  Map<String, Object> toJson() => {
        ...visitMetadata,
        'participant_id': participant.id,
        'age_years': participant.ageYears,
        'sex': sex.name,
        'height_cm': heightCm,
        'weight_kg': weightKg,
        'recordings': recordings,
      };
}

class ResearchParticipantRegistry {
  const ResearchParticipantRegistry({
    this.profiles = const [],
    this.visits = const [],
    this.selectedId,
    this.activeVisitId,
  });

  final List<ResearchParticipantProfile> profiles;
  final List<ResearchVisit> visits;
  final String? selectedId;
  final String? activeVisitId;

  ResearchParticipantProfile? get selectedProfile =>
      profiles.where((profile) => profile.id == selectedId).firstOrNull;

  ResearchVisit? get activeVisit =>
      visits.where((visit) => visit.id == activeVisitId).firstOrNull;

  ResearchVisit? get latestVisit => visits.reversed
      .where((visit) => visit.participant.id == selectedId)
      .firstOrNull;

  String get nextParticipantId =>
      'P${(profiles.length + 1).toString().padLeft(3, '0')}';

  ResearchParticipantRegistry select(String? id) {
    if (id == selectedId) return this;
    if (id != null && !profiles.any((profile) => profile.id == id)) {
      throw StateError('This participant is unavailable.');
    }
    return ResearchParticipantRegistry(
      profiles: profiles,
      visits: visits,
      selectedId: id,
    );
  }

  ResearchParticipantRegistry saveProfile(ResearchParticipantProfile profile) {
    final index = profiles.indexWhere((existing) => existing.id == profile.id);
    if (index < 0 && profile.id != nextParticipantId) {
      throw StateError('Open the participant form again to get a new ID.');
    }
    final updated = [...profiles];
    if (index < 0) {
      updated.add(profile);
    } else {
      updated[index] = profile;
    }
    return ResearchParticipantRegistry(
      profiles: List.unmodifiable(updated),
      visits: visits,
      selectedId: profile.id,
      activeVisitId: profile.id == selectedId ? activeVisitId : null,
    );
  }

  ResearchParticipantRegistry startVisit(
    double heightCm,
    double weightKg,
    DateTime date,
  ) {
    final profile = selectedProfile;
    if (profile == null) throw StateError('Select a participant first.');
    final visit = ResearchVisit(
      participant: ResearchParticipant(
        id: profile.id,
        ageYears: profile.ageAt(date),
      ),
      number: (latestVisit?.number ?? 0) + 1,
      startedAt: date,
      sex: profile.sex,
      heightCm: heightCm,
      weightKg: weightKg,
    );
    return ResearchParticipantRegistry(
      profiles: List.unmodifiable(
        profiles.map(
          (item) => item.id == profile.id
              ? profile.withMeasurements(heightCm, weightKg)
              : item,
        ),
      ),
      visits: List.unmodifiable([...visits, visit]),
      selectedId: selectedId,
      activeVisitId: visit.id,
    );
  }

  ResearchParticipantRegistry resumeLatestVisit() {
    final visit = latestVisit;
    if (visit == null) throw StateError('This participant has no visit yet.');
    return ResearchParticipantRegistry(
      profiles: profiles,
      visits: visits,
      selectedId: selectedId,
      activeVisitId: visit.id,
    );
  }

  ResearchParticipantRegistry reserveRecording() {
    final visit = activeVisit;
    if (visit == null) throw StateError('Start or resume a visit first.');
    return ResearchParticipantRegistry(
      profiles: profiles,
      visits: List.unmodifiable(
        visits.map(
          (item) => item.id == visit.id ? visit.reserveRecording() : item,
        ),
      ),
      selectedId: selectedId,
      activeVisitId: activeVisitId,
    );
  }

  factory ResearchParticipantRegistry.fromJson(Map<String, dynamic> json) {
    if (json['version'] != 1) {
      throw const FormatException('Unsupported participant registry version.');
    }
    return ResearchParticipantRegistry(
      profiles: List.unmodifiable(
        (json['profiles'] as List).map(
          (item) =>
              ResearchParticipantProfile.fromJson(item as Map<String, dynamic>),
        ),
      ),
      visits: List.unmodifiable(
        (json['visits'] as List).map(
          (item) => ResearchVisit.fromJson(item as Map<String, dynamic>),
        ),
      ),
      selectedId: json['selected_id'] as String?,
      activeVisitId: json['active_visit_id'] as String?,
    );
  }

  Map<String, Object?> toJson() => {
        'version': 1,
        'profiles': profiles.map((profile) => profile.toJson()).toList(),
        'visits': visits.map((visit) => visit.toJson()).toList(),
        'selected_id': selectedId,
        'active_visit_id': activeVisitId,
      };
}

String _twoDigits(int number) => number.toString().padLeft(2, '0');
