import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/features/studio/script_follower.dart';

void main() {
  test('partial results advance once per word, even with a repeated phrase', () {
    const script = 'One step. One step. Stop.';
    final follower = ScriptFollower(script);
    expect(follower.follow('One'), 0);
    expect(follower.follow('One step'), script.indexOf('step'));
    expect(follower.follow('One STEP!'), isNull);
    expect(follower.follow('One step one'), script.lastIndexOf('One'));
    expect(follower.follow('One step one step'), script.lastIndexOf('step'));
    expect(follower.follow('stop'), script.indexOf('Stop'));
    expect(follower.follow('stop'), isNull);
  });

  test('keeps original text offsets across emoji, punctuation, accents and apostrophes', () {
    const script = '🎥  It’s “Café”.\nDON’T—skip it.';
    final follower = ScriptFollower(script);
    expect(follower.follow("it's"), script.indexOf('It'));
    expect(follower.follow('ITS CAFÉ'), script.indexOf('Café'));
    expect(follower.follow('dont skip'), script.indexOf('skip'));
    expect(follower.follow('dont skip it'), script.lastIndexOf('it'));
  });

  test('ignores fillers, tolerates omissions and continues after recognition restarts', () {
    const script = 'Try the project and then open the settings menu.';
    final follower = ScriptFollower(script);
    expect(follower.follow('try'), 0);
    expect(follower.follow('try project'), script.indexOf('project'));
    expect(follower.follow('um open'), isNull);
    expect(follower.follow('um open the'), script.indexOf('the settings'));
    expect(follower.follow('settings menu'), script.indexOf('menu'));
  });

  test('a changed partial word can be corrected', () {
    const script = 'Save your workspace today';
    final follower = ScriptFollower(script);
    expect(follower.follow('save your work'), script.indexOf('your'));
    expect(follower.follow('save your workspace'), script.indexOf('workspace'));
    expect(follower.follow('save your workspace today'), script.indexOf('today'));
  });

  test('repeated words and a distant phrase cannot pull the script down', () {
    final follower = ScriptFollower('The first the second the third.\nHere is another example.');
    expect(follower.follow('the'), 0);
    expect(follower.follow('the the the the'), isNull);
    expect(follower.follow('here is another example'), isNull);
    expect(follower.follow('second'), isNull);
  });

  test('shortened partial results cannot replay a matched phrase', () {
    final follower = ScriptFollower('One step. One step.');
    expect(follower.follow('one step'), 4);
    expect(follower.follow('one'), isNull);
    expect(follower.follow('one step'), isNull);
    expect(follower.follow('one step one step'), 14);
  });

  test('a repeated pair of common words does not skip an unread line', () {
    final follower = ScriptFollower('And the first example. And the final one.');
    expect(follower.follow('and the'), 4);
    expect(follower.follow('and the and the'), isNull);
  });

  test('manual repositioning can skip forward or revisit a phrase', () {
    const script = 'First line.\n\nNew line.\nLast line.';
    final follower = ScriptFollower(script);
    follower.reset(script.indexOf('New') + 1);
    expect(follower.follow('new line'), script.indexOf('line', script.indexOf('New')));
    follower.reset(script.indexOf('\n'));
    expect(follower.follow('new line'), script.indexOf('line', script.indexOf('New')));
    follower.reset(-1);
    expect(follower.follow('first'), 0);
    follower.reset(script.length);
    expect(follower.follow('last line'), isNull);
  });

  test('empty scripts and non-word results do not move the cursor', () {
    expect(ScriptFollower('  ').follow('hello'), isNull);
    final follower = ScriptFollower('hello');
    expect(follower.follow('…?'), isNull);
    expect(follower.follow('hello'), 0);
  });
}
