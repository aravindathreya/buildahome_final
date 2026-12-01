import 'package:buildAhome/services/client_home_greeting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('strips trailing hyphenated project number from project_name', () {
    expect(
      clientHomeGreetingLabel(
        projectName: ' Vinod S N - 707',
        projectNumber: '707',
        fallback: '707',
      ),
      'Vinod S N',
    );
  });

  test('strips trailing spaced project number from project_name', () {
    expect(
      clientHomeGreetingLabel(
        projectName: 'Vinod S N 707',
        projectNumber: '707',
        fallback: 'Vinod S N 707',
      ),
      'Vinod S N',
    );
  });

  test('strips hyphen-glued suffix when the number is known', () {
    expect(
      clientHomeGreetingLabel(
        projectName: 'Kaveri T-1552',
        projectNumber: '1552',
      ),
      'Kaveri T',
    );
  });

  test('does not use a bare project number when a name exists in fallback', () {
    expect(
      clientHomeGreetingLabel(
        projectName: '707',
        projectNumber: '707',
        fallback: 'Vinod S N',
      ),
      'Vinod S N',
    );
  });

  test('falls back to today\'s text when no name is available', () {
    expect(
      clientHomeGreetingLabel(
        projectName: '707',
        projectNumber: '707',
        fallback: '707',
        emptyDefault: 'there',
      ),
      '707',
    );
  });

  test('uses today\'s person-name fallback when project_name is missing', () {
    expect(
      clientHomeGreetingLabel(
        projectName: null,
        projectNumber: '707',
        fallback: 'Vinod S N',
      ),
      'Vinod S N',
    );
  });

  test('keeps a name that has no number', () {
    expect(
      clientHomeGreetingLabel(projectName: 'Ms.Nihira', projectNumber: '27'),
      'Ms.Nihira',
    );
  });

  test('returns emptyDefault when nothing is stored', () {
    expect(
      clientHomeGreetingLabel(emptyDefault: 'there'),
      'there',
    );
    expect(
      clientHomeGreetingLabel(fallback: ' ', emptyDefault: 'Your'),
      'Your',
    );
  });

  test('strips a known number from "Name Number" project titles', () {
    expect(
      clientHomeGreetingLabel(
        projectName: 'Jai Krishna Pillai & Kavita Patel 1891',
        projectNumber: '1891',
      ),
      'Jai Krishna Pillai & Kavita Patel',
    );
  });
}
