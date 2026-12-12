// Stands in for Clerk in tests: nobody is signed in and the tests insert user rows themselves. `fake.users` and
// `fake.sessions` can be replaced by a test to play the part of Clerk's backend.
type AnyFn = (...args: never[]) => unknown;
export const fake: { users: Record<string, AnyFn>; sessions: Record<string, AnyFn> } = {
  users: {
    getUser: async () => {
      throw new Error("Clerk isn't available in tests; insert the user row first.");
    },
    deleteUser: async () => ({}),
  },
  sessions: {},
};
export const auth = async () => ({ userId: null });
export const clerkClient = async () => fake;
