// Public-domain hymns only: the site is public, and most worship lyrics are under copyright.

export type DemoSong = {
  title: string;
  author: string;
  key: string;
  bpm: number;
  time: string;
  sections: { name: string; lines: string[] }[];
};

export const amazingGrace: DemoSong = {
  title: "Amazing Grace",
  author: "John Newton, 1779",
  key: "G",
  bpm: 72,
  time: "3/4",
  sections: [
    {
      name: "Verse 1",
      lines: [
        "A[G]mazing [G7]grace, how [C]sweet the [G]sound",
        "That saved a wretch like [D]me",
        "I [G]once was [G7]lost, but [C]now am [G]found",
        "Was [Em]blind, but [D]now I [G]see",
      ],
    },
    {
      name: "Verse 2",
      lines: [
        "'Twas [G]grace that [G7]taught my [C]heart to [G]fear",
        "And grace my fears re[D]lieved",
        "How [G]precious [G7]did that [C]grace ap[G]pear",
        "The [Em]hour I [D]first be[G]lieved",
      ],
    },
  ],
};

export const demoSet = [
  { title: "Holy, Holy, Holy", key: "D", bpm: 92, minutes: 4.5 },
  { title: "Amazing Grace", key: "G", bpm: 72, minutes: 4 },
  { title: "Be Thou My Vision", key: "Eb", bpm: 84, minutes: 4 },
  { title: "It Is Well With My Soul", key: "C", bpm: 66, minutes: 5 },
  { title: "Come Thou Fount", key: "D", bpm: 104, minutes: 4 },
];
