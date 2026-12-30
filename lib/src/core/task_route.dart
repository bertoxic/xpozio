import 'sources.dart';
import 'types.dart';

WebBrowser requestedBrowser(String objective) {
  for (final (pattern, browser) in [
    (r'\b(?:google chrome|chrome)\b', WebBrowser.chrome),
    (r'\b(?:microsoft edge|edge browser)\b', WebBrowser.edge),
  ]) {
    if (RegExp(pattern, caseSensitive: false).hasMatch(objective)) {
      return browser;
    }
  }
  if (RegExp(
    r'^(?:please\s+)?(?:open|start|launch|use)\s+(?:the\s+)?edge\b',
    caseSensitive: false,
  ).hasMatch(objective)) {
    return WebBrowser.edge;
  }
  return WebBrowser.system;
}

OutputKind? requestedOutput(String objective) {
  if (RegExp(
    r'\b(?:write|save|create|generate|export|compile|put|make)\b.{0,85}\b(?:csv|spreadsheet)\b',
    caseSensitive: false,
    dotAll: true,
  ).hasMatch(objective)) {
    return OutputKind.csv;
  }
  if (RegExp(
    r'\b(?:write|save|create|generate|compile|put|make|export|draft|produce|prepare)\b.{0,85}\b(?:report|document|docx?|markdown)\b',
    caseSensitive: false,
    dotAll: true,
  ).hasMatch(objective)) {
    return OutputKind.markdown;
  }
  return null;
}

bool? requestedResearchDepth(String objective) {
  if (RegExp(
    r'\b(?:brief|quick|short|concise)\s+(?:research|answer|overview|summary|report|notes?)\b|\b(?:keep it brief|just (?:a summary|notes|links))\b',
    caseSensitive: false,
  ).hasMatch(objective)) {
    return false;
  }
  if (RegExp(
    r'\b(?:detailed|in[- ]depth|comprehensive|thorough|deep dive|go deeper|investigate|research|analy[sz]e)\b',
    caseSensitive: false,
  ).hasMatch(objective)) {
    return true;
  }
  return null;
}

int? requestedResearchItemCount(String objective) => int.tryParse(
  RegExp(
        r'\b([1-9]\d{0,2})\s+(?:(?:distinct|documented|concrete|specific|detailed|verified|separate|unique)\s+){0,3}(?:case studies|examples|findings|entries|items|ways|methods|recommendations|options|approaches)\b',
        caseSensitive: false,
      ).firstMatch(objective)?[1] ??
      '',
);

bool sourceOnlyObjective(String objective) {
  bool matches(String pattern) =>
      RegExp(pattern, caseSensitive: false, dotAll: true).hasMatch(objective);
  if (matches(
    r'\b(?:only use|use only|based (?:only|solely) on|rely only on|restrict.{0,25}to)\s+(?:the |these |my |this )?(?:provided |supplied |attached |uploaded |selected |gathered |saved |existing )?(?:sources|resources?|files?|documents?|data|notes?|reports?|pdfs?|spreadsheets?)\b|'
    r'\b(?:(?:without|do not|don.t|never)\s+(?:us(?:e|ing) the (?:web|internet)|search(?:ing)? the web|web search|search online|go online|browse)|no (?:web research|web search|internet)|(?:work|stay) offline|offline only)\b',
  )) {
    return true;
  }
  final explicitWeb = matches(
    r'\b(?:search|check|verify|research|look.{0,12}up)\s+(?:(?:the|on the|against the)\s+)?(?:web|internet|online|public sources)\b|\b(?:web search|web research|online sources|web sources|external sources)\b',
  );
  return !explicitWeb &&
      matches(
        r'\b(?:use|using|from|based on|according to|summarize|review|analy[sz]e|read|extract from|compare)\s+(?:(?:the|these|this|my)\s+)?(?:attached|uploaded|provided|supplied|selected|given|saved|gathered)\s+(?:source|resource|file|document|pdf|note|report|spreadsheet|data)\w*\b|'
        r'\b(?:summarize|review|analy[sz]e|read|translate|edit|compare)\s+(?:this|these)\s+(?:file|document|pdf|note|report|spreadsheet)\w*\b',
      );
}

RunSpec configureNewRunResearch(RunSpec spec, {required bool windows}) {
  final sourceOnly = sourceOnlyObjective(spec.objective);
  if (sourceOnly) {
    return RunSpec.fromJson(
      spec.toJson()
        ..['webDisabled'] = true
        ..remove('research')
        ..remove('searchScope')
        ..remove('researchLinks')
        ..remove('browserOrigin'),
    );
  }
  final reserved = spec.includePrerequisiteOutputs
      ? spec.prerequisites.length
      : 0;
  if (spec.webDisabled ||
      spec.concluding ||
      spec.research != null ||
      spec.searchScope != null ||
      spec.researchLinks.isNotEmpty ||
      spec.launchApp != null ||
      spec.installedApp != null ||
      spec.sourceIds.length + reserved >= maxRunSources) {
    return spec;
  }
  final route = inferTaskRoute(
    spec.objective,
    windows: windows,
    hasSources: spec.sourceIds.isNotEmpty,
    defaultToWeb: true,
  );
  final lookup = route.research;
  if (lookup == null ||
      ((spec.calculator || spec.paint || spec.explorer || spec.notepad) &&
          suggestResearch(spec.objective) == null)) {
    return spec;
  }
  return RunSpec.fromJson(
    spec.toJson()
      ..['research'] = validateResearch(
        ResearchRequest(lookup.kind, lookup.input, followPages: true),
      ).toJson()
      ..['defaultResearch'] = true,
  );
}

bool jobApplicationObjective(String objective) {
  if (RegExp(
    r'^\s*(?:how|explain|what|show me how)\b',
    caseSensitive: false,
  ).hasMatch(objective)) {
    return false;
  }
  return RegExp(
    r'\bapply(?:ing)?\b.{0,85}\b(?:jobs?|roles?|positions?|openings?|vacanc(?:y|ies))\b|'
    r'\b(?:jobs?|roles?|positions?|openings?|vacanc(?:y|ies))\b.{0,85}\b(?:and|then)\s+(?:please\s+)?apply\b|'
    r'\b(?:fill(?: out)?|complete|submit|send)\b.{0,65}\b(?:job|employment)\s+application\b',
    caseSensitive: false,
    dotAll: true,
  ).hasMatch(objective);
}

String? jobSearchFromObjective(String objective) {
  final role =
      RegExp(
            r'\b(?:apply\s+(?:for|to)|find|search\s+for)\s+(.+?)(?=\s+(?:and|then)\s+(?:apply|open|submit|fill)\b|[.!?]|$)',
            caseSensitive: false,
          )
          .firstMatch(
            objective.replaceAll(
              RegExp(r'https?://\S+', caseSensitive: false),
              '',
            ),
          )?[1]
          ?.trim();
  if (role == null) return null;
  final terms = role
      .replaceAll(
        RegExp(
          r'\b(?:jobs?|roles?|positions?|openings?|online|all|some|any|for me|please|that match|i can)\b',
          caseSensitive: false,
        ),
        ' ',
      )
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (terms.isEmpty ||
      !RegExp(r'[\p{L}]{2}', unicode: true).hasMatch(terms) ||
      role.length > 145 ||
      redact(role) != role) {
    return null;
  }
  return role;
}

bool desktopGuideRequest(String objective) => RegExp(
  r'\b(?:active|open|current|selected) (?:windows? )?(?:app|window)\b|'
  r'^\s*(?:please\s+)?(?:click|double.click|scroll|inspect|observe)\b.{0,120}\b(?:app|window)\b',
  caseSensitive: false,
).hasMatch(objective);

enum BuiltInUtility { calculator, paint }

class TaskRoute {
  const TaskRoute({
    this.website,
    this.webForm = false,
    this.research,
    this.calculator = false,
    this.notepad = false,
    this.paint = false,
    this.explorer = false,
    this.launchApp,
    this.openUtility,
  });

  final String? website;
  final bool webForm;
  final ResearchRequest? research;
  final bool calculator;
  final bool notepad;
  final bool paint;
  final bool explorer;
  final WindowsApp? launchApp;
  final BuiltInUtility? openUtility;
}

TaskRoute inferTaskRoute(
  String objective, {
  required bool windows,
  required bool hasSources,
  bool defaultToWeb = false,
}) {
  final task = objective.replaceAll(RegExp(r'\s+'), ' ').trim();
  bool matches(String pattern) =>
      RegExp(pattern, caseSensitive: false).hasMatch(task);
  final utility = RegExp(
    r'^(?:please )?(?:open|launch|start|bring up|use) (?:the )?(?:(?:built[- ]in|xpozio) )?(calculator|paint|painter)(?: for me)?[.!]?$',
    caseSensitive: false,
  ).firstMatch(task);
  if (utility != null) {
    return TaskRoute(
      openUtility: utility[1]!.toLowerCase() == 'calculator'
          ? BuiltInUtility.calculator
          : BuiltInUtility.paint,
    );
  }
  if (windows) {
    final launch = RegExp(
      r'^(?:please )?(?:open|launch|start|bring up|use) (?:the )?(?:(?:microsoft|windows|ms) )?(calculator|notepad|paint|file explorer|windows explorer|(?:web )?browser|(?:google )?chrome|edge)(?: for me)?[.!]?$',
      caseSensitive: false,
    ).firstMatch(task);
    if (launch != null) {
      return TaskRoute(
        launchApp: switch (launch[1]!.toLowerCase()) {
          'calculator' => WindowsApp.calculator,
          'notepad' => WindowsApp.notepad,
          'paint' => WindowsApp.paint,
          'file explorer' || 'windows explorer' => WindowsApp.explorer,
          _ => WindowsApp.browser,
        },
      );
    }
  }

  final browserRequest = matches(
    r'\b(?:browser|browse|navigate|visit|go to|follow links|web page|webpage|website|online|on the web|on the internet|google|bing|chrome|microsoft edge)\b',
  );
  final tutorial = matches(
    r'^\s*(?:what (?:is|are)|explain|tell me about|how (?:do|can|should) i|show me how to)\b',
  );
  final usesApp =
      !tutorial &&
      matches(
        r'\b(?:use|open|launch|start|write|draft|type|create|draw|compute|calculate|make|reveal|select|show|copy|save|edit|compose|put)\b',
      );
  final formRequest = matches(
    r'\b(?:fill(?: out| in)?|submit|complete|send)\b.{0,110}\b(?:form|application)\b|\b(?:form|application)\b.{0,100}\b(?:fill|submit|upload|attach|sign in)\b',
  );
  final uploadRequest = matches(
    r'\bupload\b|\battach\b.{0,80}\b(?:form|application|website|portal)\b',
  );
  final localDocument = matches(
    r'\b(?:pdf|word document|excel workbook|spreadsheet|notepad)\b',
  );
  final address = taskWebsite(
    task,
    allowBare:
        browserRequest ||
        formRequest ||
        uploadRequest ||
        matches(r'^\s*(?:please\s+)?open\b'),
  );
  final signedIn = matches(
    r'\b(?:signed[- ]in|log(?:ged)?[- ]in|sign in|login|sign-in|authenticated|behind a login)\b',
  );
  if (windows &&
      !tutorial &&
      (uploadRequest ||
          (formRequest &&
              (!localDocument ||
                  browserRequest ||
                  address != null ||
                  signedIn)) ||
          (signedIn && (browserRequest || address != null)))) {
    return TaskRoute(website: address, webForm: true);
  }

  final arithmeticInstruction = matches(
    r'^\s*(?:please\s+)?(?:multiply|divide)\s+-?\d[\d,.]*\s+by\s+-?\d|'
    r'^\s*(?:please\s+)?subtract\s+-?\d[\d,.]*\s+from\s+-?\d|'
    r'^\s*(?:please\s+)?add\s+-?\d[\d,.]*\s+(?:and|to)\s+-?\d',
  );
  final calculator =
      arithmeticInstruction ||
      (usesApp && matches(r'\b(?:(?:windows|microsoft)\s+)?calculator\b')) ||
      (matches(
            r'^\s*(?:please\s+)?(?:calculate|compute|add|subtract|multiply|divide|what is|what.s)\b',
          ) &&
          matches(
            r'\d[\d,.]*\s*(?:[+×x÷*/-]|\btimes\b|\bplus\b|\bminus\b|\bdivided by\b|\bmultiplied by\b)\s*-?\d',
          ));
  final notepad =
      windows &&
      usesApp &&
      (matches(r'\bnotepad\b') ||
          matches(
            r'\b(?:write|draft|type|create)\b.{0,80}\b(?:text editor|plain[- ]text (?:note|draft))\b',
          ));
  final paint =
      usesApp &&
      matches(
        r'\b(?:microsoft\s+paint|ms\s*paint|(?:in|using|with|open|launch|start|use)\s+(?:(?:the|xpozio|built[- ]in)\s+)*paint(?:er)?)\b|'
        r'\b(?:draw|create|make|generate)\b.{0,55}\bbitmap\b|'
        r'\b(?:draw|sketch)\b.{0,48}\b(?:circle|ellipse|rectangle)\b',
      );
  final explorer =
      windows &&
      usesApp &&
      matches(
        r'\b(?:file|windows)\s+explorer\b|\b(?:open|show|reveal|select)\b.{0,60}\b(?:output folder|generated file)\b',
      );
  final ResearchRequest? lookup;
  final needsFreshWeb = matches(
    r'\b(?:latest|recent|current|today(?:.s)?|this week)\s+(?:news|headlines|updates|prices|job listings|job openings)\b|\b(?:search the web|look up online|search online)\b',
  );
  final sourcesOnly = sourceOnlyObjective(task);
  if (sourcesOnly ||
      (defaultToWeb && (redact(task) != task || task.contains('[redacted]')))) {
    lookup = null;
  } else if (address != null &&
      (browserRequest || !hasSources || defaultToWeb)) {
    lookup = ResearchRequest(
      windows ? ResearchKind.browser : ResearchKind.page,
      address,
    );
  } else if (!hasSources || browserRequest || needsFreshWeb || defaultToWeb) {
    lookup = suggestResearch(
      task,
      defaultToWeb:
          defaultToWeb && !calculator && !paint && !notepad && !explorer,
    );
  } else {
    lookup = null;
  }
  return TaskRoute(
    website: address,
    research: lookup,
    calculator: calculator,
    notepad: notepad,
    paint: paint,
    explorer: explorer,
  );
}

String? installedAppRequest(String objective) {
  final match = RegExp(
    r'^\s*(?:please\s+)?(?:open|launch|start|bring up)\s+(.+?)'
    r'(?:\s+for me)?[.!]?\s*$',
    caseSensitive: false,
  ).firstMatch(objective);
  var label = match?[1]?.trim();
  if (label == null) return null;
  if (label.startsWith('"') && label.endsWith('"') && label.length > 2) {
    label = label.substring(1, label.length - 1).trim();
  }
  return label.isNotEmpty &&
          label.length <= 120 &&
          !RegExp(r'[\\/:<>";]').hasMatch(label) &&
          !RegExp(
            r'\b(?:and then|then|and (?:open|search|find|create|write|show|save))\b',
            caseSensitive: false,
          ).hasMatch(label)
      ? label
      : null;
}

List<InstalledApp> matchInstalledApps(List<InstalledApp> apps, String query) {
  final exact = query.toLowerCase();
  final matches = apps
      .where((app) => app.label.toLowerCase() == exact)
      .toList();
  if (matches.isNotEmpty) return matches;
  final shorter = exact
      .replaceFirst(RegExp(r'^the\s+'), '')
      .replaceFirst(RegExp(r'\s+app$'), '');
  return apps.where((app) => app.label.toLowerCase() == shorter).toList();
}

String? taskWebsite(String task, {required bool allowBare}) {
  final link = RegExp(
    r'https://[^\s<>"\]]+',
    caseSensitive: false,
  ).firstMatch(task);
  var input = link?[0];
  if (input == null && allowBare) {
    final domains = RegExp(
      r'(?<![a-z0-9@./\\-])((?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,24}(?:/[^\s<>"\]]*)?)',
      caseSensitive: false,
    ).allMatches(task);
    for (final match in domains) {
      final domain = match[1]!;
      final suffix = domain.split('/').first.split('.').last.toLowerCase();
      if (!{
        'txt',
        'pdf',
        'doc',
        'docx',
        'csv',
        'xls',
        'xlsx',
        'png',
        'jpg',
        'bmp',
        'zip',
        'exe',
      }.contains(suffix)) {
        input = 'https://$domain';
        break;
      }
    }
  }
  if (input == null) return null;
  try {
    return publicAddress(
      input.replaceFirst(RegExp(r'[),.!;:]+$'), ''),
    ).toString();
  } on FormatException {
    return null;
  }
}
