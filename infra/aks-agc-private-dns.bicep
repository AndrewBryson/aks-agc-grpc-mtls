param gatewayHostName string
param privateEndpointIp string
param virtualNetworkId string

// Scope the DNS override to this frontend rather than all Azure ALB hostnames.
resource privateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: gatewayHostName
  location: 'global'
}

resource virtualNetworkLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  name: 'agc-vnet'
  parent: privateDnsZone
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: virtualNetworkId
    }
  }
}

resource frontendRecord 'Microsoft.Network/privateDnsZones/A@2024-06-01' = {
  name: '@'
  parent: privateDnsZone
  properties: {
    ttl: 60
    aRecords: [
      {
        ipv4Address: privateEndpointIp
      }
    ]
  }
}
