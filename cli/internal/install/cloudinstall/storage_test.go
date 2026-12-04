// Copyright (c) Microsoft Corporation.
// Licensed under the MIT License.

package cloudinstall

import (
	"encoding/json"
	"testing"

	"github.com/stretchr/testify/require"
)

func TestStorageAccountDeniesAnonymousAccessInBothNetworkModes(t *testing.T) {
	for _, private := range []bool{false, true} {
		properties := storageAccountProperties(&StorageAccountConfig{DnsEndpointType: "Standard"}, private)
		data, err := json.Marshal(properties)
		require.NoError(t, err)

		var payload map[string]any
		require.NoError(t, json.Unmarshal(data, &payload))
		require.Equal(t, false, payload["allowBlobPublicAccess"])
		if private {
			require.Equal(t, "Disabled", payload["publicNetworkAccess"])
		} else {
			require.NotContains(t, payload, "publicNetworkAccess")
		}
	}
}
