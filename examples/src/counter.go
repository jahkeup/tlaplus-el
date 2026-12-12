// Package counter implements the Counter spec.
//
// tlaplus-dev-mode is on here because of the annotation below: C-c + t
// checks the model wired to this code, C-c + s the whole suite.
//
// tlaplus-model: ../specs/Counter.cfg#Bounded
package counter

// Counter counts up to Max.
type Counter struct{ X, Max int }

// Next advances the counter, as Next in specs/Counter.tla.
func (c *Counter) Next() bool {
	if c.X >= c.Max {
		return false
	}
	c.X++
	return true
}
