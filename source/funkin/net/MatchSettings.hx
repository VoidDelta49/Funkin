package funkin.net;

/**
 * How the two players split a song in a LAN match.
 */
enum abstract MatchMode(Int) from Int to Int
{
  /**
   * One player sings as Boyfriend, the other as the opponent. The health bar is a tug of war.
   * The sides have different charts, so the winner is whoever scored the bigger share of their own side's maximum.
   */
  var Versus = 0;

  /**
   * Both players play Boyfriend's notes on the same chart, and the CPU sings the opponent.
   * Highest score wins. Songs made for one player (like Blazin) always use this.
   */
  var BothBoyfriend = 1;

  public function label():String
  {
    return switch (abstract)
    {
      case BothBoyfriend: 'Both play Boyfriend';
      default: 'Versus';
    }
  }
}

/**
 * Which side of the chart a player sings in Versus.
 */
enum abstract MatchSide(Int) from Int to Int
{
  var Boyfriend = 0;
  var Opponent = 1;

  public inline function other():MatchSide
  {
    return this == 0 ? Opponent : Boyfriend;
  }

  public function label():String
  {
    return this == 0 ? 'Boyfriend' : 'Opponent';
  }
}
