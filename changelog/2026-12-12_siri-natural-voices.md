# Natural Siri voices first

- The voice pickers in Settings and on the floating bar mark natural Siri voices with **Natural** and put the others under **Other Voices**. With no natural voice on the Mac, the list stays flat.
- If no Siri voice was picked, the default is now a natural one in the user's language, before one with exact highlighting.
- "Natural" comes from the speech service: voice type 6 is `natural`, type 4 is `neural`. The catalogue cannot tell them apart for installed voices, because both kinds share a name (Simone is listed as natural, but the installed one is neural).
- A voice that is on the Mac in both kinds is listed once, as the kind the service picks.
- Known gap: the Download menu hides a natural voice when its neural version is installed, as both have the same ID.

## Siri and Apple told apart

- The **Apple** model is now called **System Voice**, as Siri's voices are Apple's too. The saved setting is unchanged.
- Settings describes the selected model under the picker, and the README compares the two. The Playback pane is 30 pt taller for it.

## Marked in the Siri Voices row too

- The marks were only in the **Voice** menu, which lists Siri's voices only while Siri is the selected model. With another model selected, Settings showed no mark at all.
- The **Siri Voices** row now names the natural and other voices on the Mac, and its Download menu marks each voice as natural.
