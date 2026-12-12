import 'api_client.dart';

/// The tenant's onboarding-tour progress (Day 40). Mirrors the backend payload
/// `{progress: {welcome_seen, invite_team, import_leads, wa_template, tour_completed}}`
/// from src/routes/onboarding.js.
class OnboardingProgress {
  final bool welcomeSeen;
  final bool inviteTeam;
  final bool importLeads;
  final bool waTemplate;
  final bool tourCompleted;

  const OnboardingProgress({
    this.welcomeSeen = false,
    this.inviteTeam = false,
    this.importLeads = false,
    this.waTemplate = false,
    this.tourCompleted = false,
  });

  factory OnboardingProgress.fromJson(Map<String, dynamic> j) =>
      OnboardingProgress(
        welcomeSeen: j['welcome_seen'] == true,
        inviteTeam: j['invite_team'] == true,
        importLeads: j['import_leads'] == true,
        waTemplate: j['wa_template'] == true,
        tourCompleted: j['tour_completed'] == true,
      );
}

/// Thin wrapper over the onboarding endpoints (versioned `/v1/...`, per src/server.js).
/// All I/O flows through [ApiClient] so the bearer-token + 401→refresh interceptor applies.
class OnboardingApi {
  OnboardingApi(this._client);

  final ApiClient _client;

  /// `GET /v1/onboarding/progress` — the tour state (a zero-state row is created
  /// lazily server-side, so this never 404s for a fresh or legacy tenant).
  Future<OnboardingProgress> getProgress() async {
    final res = await _client.dio.get('/v1/onboarding/progress');
    final data = res.data as Map<String, dynamic>;
    return OnboardingProgress.fromJson(
      data['progress'] as Map<String, dynamic>,
    );
  }

  /// `PATCH /v1/onboarding/progress` — mark ONE step done. [step] is one of
  /// welcome_seen | invite_team | import_leads | wa_template | tour_completed.
  Future<OnboardingProgress> markStep(String step) async {
    final res = await _client.dio.patch(
      '/v1/onboarding/progress',
      data: {'step': step},
    );
    final data = res.data as Map<String, dynamic>;
    return OnboardingProgress.fromJson(
      data['progress'] as Map<String, dynamic>,
    );
  }
}
