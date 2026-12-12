// Stands in for Clerk in tests: nobody is signed in, the tests insert user rows themselves, and deleting a Clerk
// user always works.
export const auth = async () => ({ userId: null });
export const clerkClient = async () => ({
  users: {
    getUser: async () => {
      throw new Error("Clerk isn't available in tests; insert the user row first.");
    },
    deleteUser: async () => ({}),
  },
});
